#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "sxd_manga_native.h"
#include "sxd_manga_descramble.h"

#include <avif/avif.h>
#include <fcntl.h>
#include <jxl/decode.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct {
  const uint8_t *data;
  size_t len;
  const SxdTileRequest *req; // 空指针只探测头部。
  const int32_t *cancel_flag;
  SxdImageInfo *info;
  SxdDecodedTile *tile;
  const SxdDescrambleSpec *spec;
  SxdSamplePlan plan;
  SxdTileRequest bounded;
} Image;

static bool cancelled(const Image *image) {
  return sxd_manga_cancelled(image->cancel_flag);
}

// 宽高均为 uint32，先乘宽高，再用除法核对通道数和地址空间。
static bool fits_work(const Image *image, uint32_t width, uint32_t height,
                      uint32_t bytes_per_pixel) {
  const uint64_t pixels = (uint64_t)width * height;
  return pixels && bytes_per_pixel && pixels <= PTRDIFF_MAX / bytes_per_pixel &&
         pixels <= image->req->max_working_bytes / bytes_per_pixel;
}

static int prepare_tile(Image *image) {
  if (cancelled(image)) return SXD_STATUS_CANCELLED;
  const SxdImageInfo *info = image->info;
  const SxdTileRequest *req = image->req;
  const uint32_t sample = req->sample_size;
  if (!req->width || !req->height || req->x >= info->width ||
      req->y >= info->height || req->width > info->width - req->x ||
      req->height > info->height - req->y || req->premultiply_alpha > 1 ||
      !(sample == 1 || sample == 2 || sample == 4 || sample == 8)) {
    return SXD_STATUS_INVALID_ARGUMENT;
  }
  const uint32_t width = 1 + (req->width - 1) / sample;
  const uint32_t height = 1 + (req->height - 1) / sample;
  const uint64_t pixels = (uint64_t)width * height;
  if (width > UINT32_MAX / 4 || pixels > PTRDIFF_MAX / 4 ||
      pixels > req->max_output_bytes / 4 || !req->max_working_bytes ||
      (info->decode_mode == SXD_DECODE_BOUNDED_FULL &&
       !fits_work(image, info->width, info->height, 4))) {
    return SXD_STATUS_LIMIT_EXCEEDED;
  }
  if (image->spec) {
    int status = sxd_plan_samples(&image->plan, image->spec, info, req, width * 4,
                                  image->cancel_flag);
    if (status != SXD_STATUS_OK) return status;
    image->bounded = *req;
    image->bounded.max_working_bytes -= image->plan.bytes;
    image->req = &image->bounded;
    if (!image->req->max_working_bytes ||
        (info->decode_mode == SXD_DECODE_BOUNDED_FULL &&
         !fits_work(image, info->width, info->height, 4)))
      return SXD_STATUS_LIMIT_EXCEEDED;
  }
  const size_t size = (size_t)pixels * 4;
  uint8_t *buffer = malloc(size);
  if (!buffer) return SXD_STATUS_OUT_OF_MEMORY;
  *image->tile =
      (SxdDecodedTile){buffer, size, width, height, width * 4, info->format};
  return SXD_STATUS_OK;
}

static void premultiply_row(uint8_t *rgba, uint32_t width) {
  for (uint32_t i = 0; i < width; ++i, rgba += 4) {
    for (int c = 0; c < 3; ++c)
      rgba[c] = (uint8_t)((rgba[c] * rgba[3] + 127) / 255);
  }
}

static void copy_row(const Image *image, const uint8_t *source_row,
                     uint32_t output_y) {
  const SxdDecodedTile *tile = image->tile;
  const SxdTileRequest *req = image->req;
  const uint8_t *src = source_row + (size_t)req->x * 4;
  uint8_t *dst = tile->pixels + (size_t)output_y * tile->stride;
  memcpy(dst, src, tile->stride);
  if (req->premultiply_alpha) premultiply_row(dst, tile->width);
}

// 按原图边界截断末块，保证对齐瓦片与整帧缩小后裁切的像素一致。
static uint32_t box_span(uint32_t sample, uint32_t remaining) {
  return remaining < sample ? remaining : sample;
}

// 最多 8×8 个像素。先乘透明度，整块合计后只舍入一次，避免透明色渗入网点。
static void add_box_row(uint32_t sum[4], const uint8_t *src, uint32_t width,
                        bool premultiply) {
  for (uint32_t x = 0; x < width; ++x, src += 4) {
    const uint32_t weight = premultiply ? src[3] : 1;
    for (int c = 0; c < 3; ++c) sum[c] += src[c] * weight;
    sum[3] += src[3];
  }
}

static void write_box(uint8_t *dst, const uint32_t sum[4], uint32_t count,
                      bool premultiply) {
  const uint32_t divisor = premultiply ? 255 * count : count;
  for (int c = 0; c < 3; ++c)
    dst[c] = (uint8_t)((sum[c] + divisor / 2) / divisor);
  dst[3] = (uint8_t)((sum[3] + count / 2) / count);
}

static int copy_tile(Image *image, const uint8_t *rgba) {
  const size_t stride = (size_t)image->info->width * 4;
  if (image->spec) {
    sxd_start_scan(&image->plan);
    while (image->plan.count) {
      if (cancelled(image)) return SXD_STATUS_CANCELLED;
      const uint8_t *row = rgba + stride * image->plan.blocks[0].y;
      sxd_blit_scanline(&image->plan, row, 0, image->req->sample_size,
                        image->tile->pixels);
    }
    return SXD_STATUS_OK;
  }
  const SxdTileRequest *req = image->req;
  const uint32_t sample = req->sample_size;
  for (uint32_t y = 0; y < image->tile->height; ++y) {
    if (cancelled(image)) return SXD_STATUS_CANCELLED;
    const uint32_t src_y = req->y + y * sample;
    const uint8_t *row = rgba + stride * src_y;
    if (sample == 1) {
      copy_row(image, row, y);
      continue;
    }
    const uint32_t rows = box_span(sample, image->info->height - src_y);
    uint8_t *dst = image->tile->pixels + (size_t)y * image->tile->stride;
    for (uint32_t x = 0; x < image->tile->width; ++x, dst += 4) {
      const uint32_t src_x = req->x + x * sample;
      const uint32_t cols = box_span(sample, image->info->width - src_x);
      uint32_t sum[4] = {0};
      for (uint32_t i = 0; i < rows; ++i)
        add_box_row(sum, row + i * stride + (size_t)src_x * 4, cols, req->premultiply_alpha);
      write_box(dst, sum, rows * cols, req->premultiply_alpha);
    }
  }
  return SXD_STATUS_OK;
}

#include "sxd_manga_scanlines.inc"
#include "sxd_manga_region.inc"

static int read_avif(Image *image, avifDecoder *decoder) {
  decoder->maxThreads = 1;
  decoder->imageDimensionLimit = AVIF_DEFAULT_IMAGE_DIMENSION_LIMIT;
  decoder->imageSizeLimit = AVIF_DEFAULT_IMAGE_SIZE_LIMIT;
  decoder->ignoreXMP = decoder->ignoreExif = AVIF_TRUE;
  if (avifDecoderSetIOMemory(decoder, image->data, image->len) != AVIF_RESULT_OK)
    return SXD_STATUS_OUT_OF_MEMORY;
  if (avifDecoderParse(decoder) != AVIF_RESULT_OK || decoder->imageCount <= 0)
    return SXD_STATUS_CORRUPT;
  SxdImageInfo *info = image->info;
  const avifImage *frame = decoder->image;
  info->width = frame->width;
  info->height = frame->height;
  info->frame_count = (uint32_t)decoder->imageCount;
  info->is_animated = decoder->imageCount > 1;
  info->has_alpha = decoder->alphaPresent;

  // MIAF 先按 90 度逆时针旋转，再沿指定轴翻转。返回原图尺寸和等价 EXIF。
  static const uint8_t orientation[3][4] = {
      {1, 8, 3, 6}, {4, 5, 2, 7}, {2, 7, 4, 5}};
  const unsigned angle =
      (frame->transformFlags & AVIF_TRANSFORM_IROT) ? frame->irot.angle : 0;
  const unsigned mirror =
      (frame->transformFlags & AVIF_TRANSFORM_IMIR) ? 1u + frame->imir.axis : 0;
  if (angle > 3 || mirror > 2) return SXD_STATUS_CORRUPT;
  info->exif_orientation = orientation[mirror][angle];
  if (!image->req) return SXD_STATUS_OK;
  int status = prepare_tile(image);
  if (status != SXD_STATUS_OK) return status;

  // 解析容器后再把更小的像素限额传给 dav1d，约束实际 AV1 帧。
  uint64_t pixels = image->req->max_working_bytes / 4;
  if (pixels < decoder->imageSizeLimit) decoder->imageSizeLimit = (uint32_t)pixels;
  avifResult result = avifDecoderNextImage(decoder);
  if (result == AVIF_RESULT_OUT_OF_MEMORY) return SXD_STATUS_OUT_OF_MEMORY;
  frame = decoder->image;
  if (result != AVIF_RESULT_OK || frame->width != info->width ||
      frame->height != info->height)
    return SXD_STATUS_CORRUPT;
  if (cancelled(image)) return SXD_STATUS_CANCELLED;
  avifRGBImage rgb;
  avifRGBImageSetDefaults(&rgb, frame);
  rgb.depth = 8;
  rgb.format = AVIF_RGB_FORMAT_RGBA;
  rgb.alphaPremultiplied = AVIF_FALSE;
  rgb.maxThreads = 1;
  rgb.rowBytes = info->width * 4;
  rgb.pixels = malloc((size_t)rgb.rowBytes * info->height);
  if (!rgb.pixels) return SXD_STATUS_OUT_OF_MEMORY;
  result = avifImageYUVToRGB(frame, &rgb);
  status =
      result == AVIF_RESULT_OK ? copy_tile(image, rgb.pixels) : SXD_STATUS_CORRUPT;
  free(rgb.pixels);
  return status;
}

static int decode_avif(Image *image) {
  avifDecoder *decoder = avifDecoderCreate();
  if (!decoder) return SXD_STATUS_OUT_OF_MEMORY;
  int status = read_avif(image, decoder);
  avifDecoderDestroy(decoder);
  return status;
}

// 复用 Dart worker 线程。即便一次 ProcessInput 要解码整帧，组间也能响应取消。
static JxlParallelRetCode jxl_run(void *context, void *opaque,
                                  JxlParallelRunInit init,
                                  JxlParallelRunFunction run, uint32_t start,
                                  uint32_t end) {
  int status = init(opaque, 1);
  if (status) return status;
  for (uint32_t i = start; i < end; ++i) {
    if (cancelled(context)) return JXL_PARALLEL_RET_RUNNER_ERROR;
    run(opaque, i, 0);
  }
  return JXL_PARALLEL_RET_SUCCESS;
}

static int read_jxl(Image *image, JxlDecoder *decoder, uint8_t **pixels) {
  const int events =
      JXL_DEC_BASIC_INFO | (image->req ? JXL_DEC_FULL_IMAGE : JXL_DEC_FRAME);
  if (JxlDecoderSetParallelRunner(decoder, jxl_run, image) != JXL_DEC_SUCCESS ||
      JxlDecoderSetKeepOrientation(decoder, JXL_TRUE) != JXL_DEC_SUCCESS ||
      JxlDecoderSetUnpremultiplyAlpha(decoder, JXL_TRUE) != JXL_DEC_SUCCESS ||
      JxlDecoderSubscribeEvents(decoder, events) != JXL_DEC_SUCCESS ||
      JxlDecoderSetInput(decoder, image->data, image->len) != JXL_DEC_SUCCESS)
    return SXD_STATUS_CORRUPT;
  JxlDecoderCloseInput(decoder);
  JxlBasicInfo basic;
  if (JxlDecoderProcessInput(decoder) != JXL_DEC_BASIC_INFO ||
      JxlDecoderGetBasicInfo(decoder, &basic) != JXL_DEC_SUCCESS)
    return SXD_STATUS_CORRUPT;
  SxdImageInfo *info = image->info;
  info->width = basic.xsize;
  info->height = basic.ysize;
  info->exif_orientation = basic.orientation;
  info->is_animated = basic.have_animation;
  info->has_alpha = basic.alpha_bits != 0;
  if (!image->req) {
    if (!basic.have_animation) return SXD_STATUS_OK;
    // 只订阅可显示帧头，libjxl 按目录跳过内部子帧和压缩像素。
    info->frame_count = 0;
    JxlDecoderStatus event;
    while ((event = JxlDecoderProcessInput(decoder)) == JXL_DEC_FRAME) {
      if (cancelled(image)) return SXD_STATUS_CANCELLED;
      if (info->frame_count == UINT32_MAX) return SXD_STATUS_LIMIT_EXCEEDED;
      ++info->frame_count;
    }
    return event == JXL_DEC_SUCCESS && info->frame_count ? SXD_STATUS_OK
                                                         : SXD_STATUS_CORRUPT;
  }
  int status = prepare_tile(image);
  if (status != SXD_STATUS_OK) return status;
  const size_t size = (size_t)basic.xsize * basic.ysize * 4;
  const JxlPixelFormat format = {4, JXL_TYPE_UINT8, JXL_NATIVE_ENDIAN, 0};
  if (JxlDecoderProcessInput(decoder) != JXL_DEC_NEED_IMAGE_OUT_BUFFER)
    return SXD_STATUS_CORRUPT;
  *pixels = malloc(size);
  if (!*pixels) return SXD_STATUS_OUT_OF_MEMORY;
  if (JxlDecoderSetImageOutBuffer(decoder, &format, *pixels, size) !=
          JXL_DEC_SUCCESS ||
      JxlDecoderProcessInput(decoder) != JXL_DEC_FULL_IMAGE)
    return SXD_STATUS_CORRUPT;
  return copy_tile(image, *pixels);
}

// 单线程 libjxl 仍可能由小画布引用更大的隐藏帧。限制其托管分配总量，
// 归还时按原始长度退回预算。分配头保留 malloc 的最大自然对齐。
typedef struct {
  size_t remaining;
  bool exceeded;
} JxlBudget;

typedef union {
  size_t bytes;
  max_align_t alignment;
} JxlAllocation;

static void *jxl_alloc(void *opaque, size_t size) {
  JxlBudget *budget = opaque;
  if (budget->remaining < sizeof(JxlAllocation) ||
      size > budget->remaining - sizeof(JxlAllocation)) {
    budget->exceeded = true;
    return NULL;
  }
  const size_t bytes = sizeof(JxlAllocation) + size;
  JxlAllocation *block = malloc(bytes);
  if (!block) return NULL;
  block->bytes = bytes;
  budget->remaining -= bytes;
  return block + 1;
}

static void jxl_free(void *opaque, void *address) {
  if (!address) return;
  JxlBudget *budget = opaque;
  JxlAllocation *block = (JxlAllocation *)address - 1;
  budget->remaining += block->bytes;
  free(block);
}

static int decode_jxl(Image *image) {
  // 即使是 32×24 的样本，单线程解码器也有约 450 KiB 的工作开销。
  // 仅解码器内部预算设 1 MiB 下限，整图 RGBA 缓冲仍严格按请求核对。
  const size_t minimum = 1u << 20;
  const uint64_t work = image->req ? image->req->max_working_bytes : 0;
  JxlBudget budget = {.remaining = work > PTRDIFF_MAX ? PTRDIFF_MAX
                                   : work > minimum   ? (size_t)work
                                                      : minimum};
  const JxlMemoryManager memory = {&budget, jxl_alloc, jxl_free};
  JxlDecoder *decoder = JxlDecoderCreate(&memory);
  if (!decoder) return SXD_STATUS_OUT_OF_MEMORY;
  uint8_t *pixels = NULL;
  int status = read_jxl(image, decoder, &pixels);
  JxlDecoderDestroy(decoder);
  free(pixels);
  return budget.exceeded ? SXD_STATUS_LIMIT_EXCEEDED : status;
}

static int read_region(void *context, const SxdTileRequest *req, SxdDecodedTile *tile) {
  const Image *image = context;
  SxdImageInfo info = *image->info;
  Image part = {.data = image->data, .len = image->len, .req = req,
                .cancel_flag = image->cancel_flag, .info = &info, .tile = tile};
  return info.format == SXD_FORMAT_WEBP ? decode_webp(&part) : decode_jp2(&part);
}

static int decode_region(Image *image, int (*decode)(Image *)) {
  if (!image->spec) return decode(image);
  Image probe = *image;
  probe.req = NULL;
  int status = decode(&probe);
  if (status == SXD_STATUS_OK) status = prepare_tile(image);
  if (status != SXD_STATUS_OK) return status;
  return sxd_blit_regions(&image->plan, image->req, image->info, image->cancel_flag,
                          image->tile->pixels, read_region, image);
}

static int dispatch_image(Image *image) {
  const uint8_t *data = image->data;
  const size_t len = image->len;
  SxdImageInfo *info = image->info;
  *info = (SxdImageInfo){.exif_orientation = 1, .frame_count = 1};
  if (len >= 2 && data[0] == 0xff && data[1] == 0xd8) {
    info->format = SXD_FORMAT_JPEG;
    info->decode_mode = SXD_DECODE_SCANLINE;
    return decode_jpeg(image);
  }
  if (len >= 8 && !png_sig_cmp(data, 0, 8)) {
    info->format = SXD_FORMAT_PNG;
    info->decode_mode = SXD_DECODE_SCANLINE;
    return decode_png(image);
  }
  if (len >= 12 && !memcmp(data, "RIFF", 4) && !memcmp(data + 8, "WEBP", 4)) {
    info->format = SXD_FORMAT_WEBP;
    info->decode_mode = SXD_DECODE_REGION;
    return decode_region(image, decode_webp);
  }
  if ((len >= 12 && !memcmp(data,
                            "\0\0\0\x0c"
                            "jP  \r\n\x87\n",
                            12)) ||
      (len >= 4 && !memcmp(data, "\xff\x4f\xff\x51", 4))) {
    info->format = SXD_FORMAT_JP2;
    info->decode_mode = SXD_DECODE_REGION;
    return decode_region(image, decode_jp2);
  }
  if (len >= 12 && !memcmp(data + 4, "ftyp", 4) &&
      avifPeekCompatibleFileType(&(avifROData){data, len})) {
    info->format = SXD_FORMAT_AVIF;
    info->decode_mode = SXD_DECODE_BOUNDED_FULL;
    return decode_avif(image);
  }
  JxlSignature signature = JxlSignatureCheck(data, len);
  if (signature == JXL_SIG_CODESTREAM || signature == JXL_SIG_CONTAINER) {
    info->format = SXD_FORMAT_JXL;
    info->decode_mode = SXD_DECODE_BOUNDED_FULL;
    return decode_jxl(image);
  }
  return SXD_STATUS_UNSUPPORTED;
}

// 文件只借用租约内不可变的普通文件，按需调页，不为读头或裁片复制整份输入。
static int map_image(const char *path, Image *image) {
  if (!path || !*path) return SXD_STATUS_INVALID_ARGUMENT;
  int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return SXD_STATUS_IO;
  struct stat st;
  int status = SXD_STATUS_IO;
  if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode)) {
    if (st.st_size <= 0) {
      status = SXD_STATUS_CORRUPT;
    } else if ((uintmax_t)st.st_size > PTRDIFF_MAX) {
      status = SXD_STATUS_LIMIT_EXCEEDED;
    } else {
      image->len = (size_t)st.st_size;
      void *data = mmap(NULL, image->len, PROT_READ, MAP_PRIVATE, fd, 0);
      if (data != MAP_FAILED) {
        image->data = data;
        status = SXD_STATUS_OK;
      }
    }
  }
  close(fd);
  return status;
}

static int32_t process_image(Image image, const char *path, bool file, char *err,
                             size_t cap) {
  static const char *const messages[] = {
      [SXD_STATUS_OK] = "",
      [SXD_STATUS_INVALID_ARGUMENT] = "Invalid image or tile argument",
      [SXD_STATUS_IO] = "Image I/O failed",
      [SXD_STATUS_UNSUPPORTED] = "Image format unavailable",
      [SXD_STATUS_CORRUPT] = "Invalid or damaged image",
      [SXD_STATUS_LIMIT_EXCEEDED] = "Image limit exceeded",
      [SXD_STATUS_CANCELLED] = "Image operation cancelled",
      [SXD_STATUS_OUT_OF_MEMORY] = "Image allocation failed",
  };
  // 只有完整的解码请求才可借用栈上元数据。空请求不能降级为探测。
  SxdImageInfo info;
  if (image.req && image.tile) image.info = &info;
  if (image.tile) *image.tile = (SxdDecodedTile){0};
  int status = SXD_STATUS_OK;
  if (!image.info || (!file && (!image.data || !image.len))) {
    status = SXD_STATUS_INVALID_ARGUMENT;
  } else if (cancelled(&image)) {
    status = SXD_STATUS_CANCELLED;
  } else if (image.len > PTRDIFF_MAX) {
    status = SXD_STATUS_LIMIT_EXCEEDED;
  } else if (file) {
    status = map_image(path, &image);
  }
  if (status == SXD_STATUS_OK) {
    status = dispatch_image(&image);
    free(image.plan.blocks);
    if (file) munmap((void *)image.data, image.len);
    if (status == SXD_STATUS_OK && image.spec && image.req->premultiply_alpha) {
      SxdDecodedTile *tile = image.tile;
      for (uint32_t y = 0; y < tile->height && !cancelled(&image); ++y)
        premultiply_row(tile->pixels + (size_t)y * tile->stride, tile->width);
    }
    if (cancelled(&image)) status = SXD_STATUS_CANCELLED;
  }
  if (status != SXD_STATUS_OK) {
    if (image.info) *image.info = (SxdImageInfo){0};
    if (image.tile) {
      free(image.tile->pixels);
      *image.tile = (SxdDecodedTile){0};
    }
  }
  if (err && cap) snprintf(err, cap, "%s", messages[status]);
  return status;
}

int32_t sxd_manga_image_probe_memory(const uint8_t *data, size_t length,
                                     const int32_t *cancel_flag,
                                     SxdImageInfo *out_info, char *err_buf,
                                     size_t err_cap) {
  Image image = {
      .data = data, .len = length, .cancel_flag = cancel_flag, .info = out_info};
  return process_image(image, NULL, false, err_buf, err_cap);
}

int32_t sxd_manga_image_probe_file(const char *path, const int32_t *cancel_flag,
                                   SxdImageInfo *out_info, char *err_buf,
                                   size_t err_cap) {
  Image image = {.cancel_flag = cancel_flag, .info = out_info};
  return process_image(image, path, true, err_buf, err_cap);
}

int32_t sxd_manga_image_decode_tile_memory(const uint8_t *data, size_t length,
                                           const SxdTileRequest *request,
                                           const int32_t *cancel_flag,
                                           SxdDecodedTile *out_tile, char *err_buf,
                                           size_t err_cap) {
  Image image = {.data = data, .len = length, .req = request,
                 .cancel_flag = cancel_flag, .tile = out_tile};
  return process_image(image, NULL, false, err_buf, err_cap);
}

int32_t sxd_manga_image_decode_tile_file(const char *path,
                                         const SxdTileRequest *request,
                                         const int32_t *cancel_flag,
                                         SxdDecodedTile *out_tile, char *err_buf,
                                         size_t err_cap) {
  Image image = {.req = request, .cancel_flag = cancel_flag, .tile = out_tile};
  return process_image(image, path, true, err_buf, err_cap);
}

int32_t sxd_manga_image_decode_tile_memory_descrambled(
    const uint8_t *data, size_t length, const SxdTileRequest *request,
    const SxdDescrambleSpec *spec, const int32_t *cancel_flag,
    SxdDecodedTile *out_tile, char *err_buf, size_t err_cap) {
  Image image = {.data = data, .len = length, .req = spec ? request : NULL,
                 .cancel_flag = cancel_flag, .tile = out_tile, .spec = spec};
  return process_image(image, NULL, false, err_buf, err_cap);
}

int32_t sxd_manga_image_decode_tile_file_descrambled(
    const char *path, const SxdTileRequest *request, const SxdDescrambleSpec *spec,
    const int32_t *cancel_flag, SxdDecodedTile *out_tile,
    char *err_buf, size_t err_cap) {
  Image image = {.req = spec ? request : NULL, .cancel_flag = cancel_flag,
                 .tile = out_tile, .spec = spec};
  return process_image(image, path, true, err_buf, err_cap);
}
