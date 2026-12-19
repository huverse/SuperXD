#ifndef SXD_MANGA_NATIVE_H
#define SXD_MANGA_NATIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SXD_MANGA_EXPORT __attribute__((visibility("default")))

typedef enum {
  SXD_STATUS_OK = 0,
  SXD_STATUS_INVALID_ARGUMENT = 1,
  SXD_STATUS_IO = 2,
  SXD_STATUS_UNSUPPORTED = 3,
  SXD_STATUS_CORRUPT = 4,
  SXD_STATUS_LIMIT_EXCEEDED = 5,
  SXD_STATUS_CANCELLED = 6,
  SXD_STATUS_UNSAFE_PATH = 7,
  SXD_STATUS_ENCRYPTED_ARCHIVE = 8,
  SXD_STATUS_NOT_FOUND = 9,
  SXD_STATUS_OUT_OF_MEMORY = 10,
} SxdStatus;

typedef enum {
  SXD_FORMAT_ZIP  = 1 << 0,
  SXD_FORMAT_TAR  = 1 << 1,
  SXD_FORMAT_RAR  = 1 << 2,
  SXD_FORMAT_RAR5 = 1 << 3,
  SXD_FORMAT_7Z   = 1 << 4,
  SXD_FORMAT_JPEG = 1 << 5,
  SXD_FORMAT_PNG  = 1 << 6,
  SXD_FORMAT_WEBP = 1 << 7,
  SXD_FORMAT_JP2  = 1 << 8,
  SXD_FORMAT_AVIF = 1 << 9,
  SXD_FORMAT_JXL  = 1 << 10,
} SxdFormat;

SXD_MANGA_EXPORT uint32_t sxd_manga_abi_version(void);
SXD_MANGA_EXPORT uint32_t sxd_manga_supported_formats(void);
SXD_MANGA_EXPORT void sxd_manga_free(void *ptr);

// 零初始化，可空。持有者等最后一个读写者退出后才释放。
SXD_MANGA_EXPORT void sxd_manga_cancel(int32_t *flag);
SXD_MANGA_EXPORT bool sxd_manga_is_cancelled(const int32_t *flag);
static inline bool sxd_manga_cancelled(const int32_t *flag) {
  return flag && __atomic_load_n(flag, __ATOMIC_RELAXED) != 0;
}

typedef struct {
  uint32_t max_entries, max_entry_name_bytes;
  uint64_t max_entry_bytes, max_total_uncompressed_bytes;
  const int32_t *cancel_flag;
  uint64_t max_extract_bytes; // 可按请求进一步限制目标页，0 沿用 max_entry_bytes。
} SxdArchiveLimits;

typedef struct {
  char *name;
  uint64_t size;
  uint32_t index;
} SxdArchiveEntry;

typedef struct {
  SxdArchiveEntry *entries;
  uint32_t count;
} SxdArchiveList;

typedef struct {
  const char *name;
  const uint8_t *data;
  size_t length;
} SxdCbzEntry;

// 调用方分配 out_list，list_free 仅释放内部数组和名称。索引以原始归档为准。
SXD_MANGA_EXPORT int32_t sxd_manga_archive_list_file(
    const char *path, const SxdArchiveLimits *limits, SxdArchiveList *out_list,
    char *err_buf, size_t err_cap);
SXD_MANGA_EXPORT void sxd_manga_archive_list_free(SxdArchiveList *list);
SXD_MANGA_EXPORT int32_t sxd_manga_archive_extract_entry_to_memory(
    const char *path, uint32_t entry_index, const SxdArchiveLimits *limits,
    const int32_t *cancel_flag, uint8_t **out_data, size_t *out_len,
    char *err_buf, size_t err_cap);
SXD_MANGA_EXPORT int32_t sxd_manga_archive_extract_entry_to_file(
    const char *path, uint32_t entry_index, const char *dest_path,
    const SxdArchiveLimits *limits, const int32_t *cancel_flag,
    uint64_t *out_written, char *err_buf, size_t err_cap);
SXD_MANGA_EXPORT int32_t sxd_manga_archive_write_cbz(
    const char *dest_path, const SxdCbzEntry *entries, uint32_t entry_count,
    const int32_t *cancel_flag, char *err_buf, size_t err_cap);

typedef enum {
  SXD_DECODE_REGION = 0,
  SXD_DECODE_SCANLINE = 1,
  SXD_DECODE_BOUNDED_FULL = 2,
} SxdDecodeMode;

typedef struct {
  uint32_t format, width, height, decode_mode;
  uint32_t exif_orientation, is_animated, frame_count, has_alpha;
} SxdImageInfo;

typedef struct {
  uint32_t x, y, width, height, sample_size, premultiply_alpha;
  uint64_t max_output_bytes, max_working_bytes;
} SxdTileRequest;

typedef struct {
  uint8_t *pixels;
  size_t byte_length;
  uint32_t width, height, stride, format;
} SxdDecodedTile;

// 所有数组只在调用期借用，长度以元素为单位。网格和条带指定 rows/cols，
// 固定块只指定 tile_width/tile_height。条带沿另一轴的块数必须为 1。
typedef struct {
  uint32_t mode; // 0 网格，1 固定块，2 横条，3 竖条。
  uint32_t rows, cols, tile_width, tile_height;
  uint32_t mapping; // 0 目标到源，1 源到目标。
  uint32_t remainder; // 0 余边保持原位，1 余量并入最后一行或列。
  uint32_t algorithm; // 0 显式，1 LCG，2 xorshift，3 mulberry，4 MD5 种子条带。
  uint32_t seed; // 已转换为 uint32 的种子，算法 4 使用摘要首四字节小端值。
  uint32_t order_count, transform_count;
  const uint32_t *order;
  const uint32_t *transforms; // 按目标块编号，0 原样，1/2 左右/上下翻转，3..5 顺时针 90/180/270。
} SxdDescrambleSpec;

// 原图像素坐标，不套用 EXIF。成功后用 sxd_manga_free 释放 pixels 或 out_data。
SXD_MANGA_EXPORT int32_t sxd_manga_image_probe_memory(
    const uint8_t *data, size_t length, const int32_t *cancel_flag,
    SxdImageInfo *out_info, char *err_buf, size_t err_cap);
SXD_MANGA_EXPORT int32_t sxd_manga_image_probe_file(
    const char *path, const int32_t *cancel_flag, SxdImageInfo *out_info,
    char *err_buf, size_t err_cap);
SXD_MANGA_EXPORT int32_t sxd_manga_image_decode_tile_memory(
    const uint8_t *data, size_t length, const SxdTileRequest *request,
    const int32_t *cancel_flag, SxdDecodedTile *out_tile,
    char *err_buf, size_t err_cap);
SXD_MANGA_EXPORT int32_t sxd_manga_image_decode_tile_file(
    const char *path, const SxdTileRequest *request, const int32_t *cancel_flag,
    SxdDecodedTile *out_tile, char *err_buf, size_t err_cap);
// 重排后的原图坐标。每个样点在目标画布定位，随后逆映射到未缩放的源图。
SXD_MANGA_EXPORT int32_t sxd_manga_image_decode_tile_memory_descrambled(
    const uint8_t *data, size_t length, const SxdTileRequest *request,
    const SxdDescrambleSpec *spec, const int32_t *cancel_flag,
    SxdDecodedTile *out_tile, char *err_buf, size_t err_cap);
SXD_MANGA_EXPORT int32_t sxd_manga_image_decode_tile_file_descrambled(
    const char *path, const SxdTileRequest *request, const SxdDescrambleSpec *spec,
    const int32_t *cancel_flag, SxdDecodedTile *out_tile,
    char *err_buf, size_t err_cap);

#ifdef __cplusplus
}
#endif
#endif
