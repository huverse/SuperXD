// JPEG 与 PNG 仅在此编译单元可见，错误由调用方统一转成状态码。
#include <limits.h>
#include <setjmp.h>
#include <stdio.h>
#include <jpeglib.h>
#include <jerror.h>
#include <png.h>

static uint16_t exif_u16(const uint8_t *p, bool le) {
  return le ? p[0] | (p[1] << 8) : (p[0] << 8) | p[1];
}

static uint32_t exif_u32(const uint8_t *p, bool le) {
  const uint32_t high = exif_u16(p + (le ? 2 : 0), le);
  return (high << 16) | exif_u16(p + (le ? 0 : 2), le);
}

static uint32_t exif_orientation(const uint8_t *tiff, size_t len) {
  if (len < 10) return 1;
  const bool le = memcmp(tiff, "II", 2) == 0;
  if ((!le && memcmp(tiff, "MM", 2)) || exif_u16(tiff + 2, le) != 42)
    return 1;
  const uint32_t offset = exif_u32(tiff + 4, le);
  if (offset < 8 || offset > len - 2) return 1;
  const uint16_t count = exif_u16(tiff + offset, le);
  if (count > (len - offset - 2) / 12) return 1;
  const uint8_t *entry = tiff + offset + 2;
  for (uint16_t i = 0; i < count; ++i, entry += 12) {
    if (exif_u16(entry, le) == 0x112 && exif_u16(entry + 2, le) == 3 &&
        exif_u32(entry + 4, le) == 1) {
      uint16_t orientation = exif_u16(entry + 8, le);
      if (orientation >= 1 && orientation <= 8) return orientation;
    }
  }
  return 1;
}

// jpeg_mem_src 的 APP1 完整驻留，直接读 IFD0，避免累积保存所有标记。
static boolean jpeg_app1(j_decompress_ptr jpeg) {
  struct jpeg_source_mgr *src = jpeg->src;
  if (src->bytes_in_buffer < 2) return FALSE;
  const uint8_t *p = src->next_input_byte;
  const size_t len = exif_u16(p, false);
  if (len < 2 || len > src->bytes_in_buffer) return FALSE;
  if (len >= 8 && !memcmp(p + 2, "Exif\0\0", 6)) {
    Image *image = jpeg->client_data;
    image->info->exif_orientation = exif_orientation(p + 8, len - 8);
  }
  src->next_input_byte += len;
  src->bytes_in_buffer -= len;
  return TRUE;
}

typedef struct {
  struct jpeg_error_mgr base;
  jmp_buf jump;
} JpegError;

static void jpeg_failure(j_common_ptr jpeg) {
  JpegError *error = (JpegError *)jpeg->err;
  longjmp(error->jump, 1);
}

static void jpeg_message(j_common_ptr jpeg, int level) {
  if (level < 0 && (jpeg->err->msg_code == JWRN_JPEG_EOF ||
                    jpeg->err->msg_code == JWRN_HIT_MARKER))
    jpeg_failure(jpeg);
}

static void jpeg_progress(j_common_ptr jpeg) {
  if (cancelled(jpeg->client_data)) jpeg_failure(jpeg);
}

static int jpeg_rows(Image *image, j_decompress_ptr jpeg) {
  const SxdTileRequest *req = image->req;
  SxdDecodedTile *tile = image->tile;
  const bool cmyk = jpeg->jpeg_color_space == JCS_CMYK ||
                    jpeg->jpeg_color_space == JCS_YCCK;
  jpeg->out_color_space = cmyk ? JCS_CMYK : JCS_EXT_RGBA;
  jpeg->scale_num = 1;
  // 重排时各块在源图上的采样相位不同，必须先按原分辨率解码。
  jpeg->scale_denom = image->spec ? 1 : req->sample_size;
  // 多扫描 JPEG 需要 libjpeg 暂存整图 DCT 系数，同一预算也约束虚拟数组。
  jpeg->mem->max_memory_to_use = req->max_working_bytes > LONG_MAX
                                      ? LONG_MAX : (long)req->max_working_bytes;
  struct jpeg_progress_mgr progress = {.progress_monitor = jpeg_progress};
  jpeg->progress = &progress;
  if (!jpeg_start_decompress(jpeg)) return SXD_STATUS_CORRUPT;

  SxdSamplePlan *plan = &image->plan;
  const JDIMENSION left = image->spec ? plan->left : req->x / req->sample_size;
  const JDIMENSION span = image->spec ? plan->right - left : tile->width;
  // 两侧留出色度插值所需像素。4:2:0 至少保留三个色度采样点，
  // 否则 libjpeg 对窄瓦片会切换插值算法，和整图的边缘像素不一致。
  JDIMENSION aligned = left ? left - 1 : 0;
  JDIMENSION width = span + (left - aligned);
  if (left + span < jpeg->output_width) ++width;
  if (width < 5) {
    width = jpeg->output_width < 5 ? jpeg->output_width : 5;
    if (aligned + width > jpeg->output_width)
      aligned = jpeg->output_width - width;
  }
  jpeg_crop_scanline(jpeg, &aligned, &width);
  if (!fits_work(image, width, 1, 4)) return SXD_STATUS_LIMIT_EXCEEDED;
  JSAMPARRAY row = (*jpeg->mem->alloc_sarray)((j_common_ptr)jpeg,
                                              JPOOL_IMAGE, width * 4, 1);
  const JDIMENSION group = DCTSIZE * jpeg->max_v_samp_factor / jpeg->scale_denom;
  if (image->spec) sxd_start_scan(plan);
  for (uint32_t y = 0; image->spec ? plan->count : y < tile->height; ++y) {
    if (cancelled(image)) return SXD_STATUS_CANCELLED;
    const uint32_t next = image->spec ? plan->blocks[0].y : req->y / req->sample_size + y;
    // 只从 iMCU 边界跳过完整的组，边界内逐行前进。连续跳过部分组会让灰阶图错行。
    while (jpeg->output_scanline < next) {
      if (cancelled(image)) return SXD_STATUS_CANCELLED;
      if (!(jpeg->output_scanline % group) && next - jpeg->output_scanline >= group) {
        if (jpeg_skip_scanlines(jpeg, group) != group) return SXD_STATUS_CORRUPT;
      } else if (jpeg_read_scanlines(jpeg, row, 1) != 1) {
        return SXD_STATUS_CORRUPT;
      }
    }
    if (jpeg_read_scanlines(jpeg, row, 1) != 1) return SXD_STATUS_CORRUPT;
    uint8_t *src = row[0] + 4 * (left - aligned);
    if (cmyk) {
      uint8_t *p = src;
      for (uint32_t x = 0; x < span; ++x, p += 4) {
        for (int c = 0; c < 3; ++c) {
          int value = jpeg->saw_Adobe_marker ? p[c] * p[3]
                                            : (255 - p[c]) * (255 - p[3]);
          p[c] = (uint8_t)((value + 127) / 255);
        }
        p[3] = 255;
      }
    }
    if (image->spec)
      sxd_blit_scanline(plan, src, left, req->sample_size, tile->pixels);
    else
      memcpy(tile->pixels + (size_t)y * tile->stride, src, tile->stride);
  }
  return SXD_STATUS_OK;
}

// 可变的解码器与错误上下文由外层持有，longjmp 后仍能安全释放。
static int jpeg_process(Image *image, j_decompress_ptr jpeg, JpegError *error) {
  jpeg->err = jpeg_std_error(&error->base);
  jpeg->err->error_exit = jpeg_failure;
  jpeg->err->emit_message = jpeg_message;
  if (setjmp(error->jump)) {
    if (cancelled(image)) return SXD_STATUS_CANCELLED;
    if (error->base.msg_code == JERR_NO_BACKING_STORE)
      return SXD_STATUS_LIMIT_EXCEEDED;
    if (error->base.msg_code == JERR_OUT_OF_MEMORY)
      return SXD_STATUS_OUT_OF_MEMORY;
    return SXD_STATUS_CORRUPT;
  }
  jpeg_create_decompress(jpeg);
  jpeg->client_data = image;
  jpeg_mem_src(jpeg, image->data, image->len);
  jpeg_set_marker_processor(jpeg, JPEG_APP0 + 1, jpeg_app1);
  if (jpeg_read_header(jpeg, TRUE) != JPEG_HEADER_OK) return SXD_STATUS_CORRUPT;
  image->info->width = jpeg->image_width;
  image->info->height = jpeg->image_height;
  if (jpeg_has_multiple_scans(jpeg))
    image->info->decode_mode = SXD_DECODE_BOUNDED_FULL;
  if (!image->req) return SXD_STATUS_OK;
  if (jpeg->data_precision != 8) return SXD_STATUS_UNSUPPORTED;
  int status = prepare_tile(image);
  return status == SXD_STATUS_OK ? jpeg_rows(image, jpeg) : status;
}

static int decode_jpeg(Image *image) {
  struct jpeg_decompress_struct jpeg = {0};
  JpegError error;
  int status = jpeg_process(image, &jpeg, &error);
  jpeg_destroy_decompress(&jpeg);
  return status;
}

typedef struct {
  Image *image;
  size_t offset;
  uint8_t *buffer;
  uint32_t (*sums)[4];
} PngReader;

static void png_failure(png_structp png, png_const_charp message) {
  (void)message;
  png_longjmp(png, 1);
}

static void png_notice(png_structp png, png_const_charp message) {
  (void)png;
  (void)message;
}

static void png_input(png_structp png, png_bytep data, size_t len) {
  PngReader *reader = png_get_io_ptr(png);
  if (len > reader->image->len - reader->offset || cancelled(reader->image))
    png_error(png, "input");
  memcpy(data, reader->image->data + reader->offset, len);
  reader->offset += len;
}

// acTL 必须出现在第一个 IDAT 前，仅查看 png_read_info 已读过的头部。
static void png_animation(PngReader *reader) {
  const uint8_t *data = reader->image->data;
  for (size_t offset = 8; reader->offset - offset >= 12;) {
    uint32_t len = png_get_uint_32(data + offset);
    if (len > reader->offset - offset - 12) break;
    if (len == 8 && !memcmp(data + offset + 4, "acTL", 4)) {
      uint32_t frames = png_get_uint_32(data + offset + 8);
      if (frames) {
        reader->image->info->frame_count = frames;
        reader->image->info->is_animated = frames > 1;
      }
      break;
    }
    offset += (size_t)len + 12;
  }
}

static int png_rows(PngReader *reader, png_structp png, png_infop info) {
  if (setjmp(png_jmpbuf(png)))
    return cancelled(reader->image) ? SXD_STATUS_CANCELLED : SXD_STATUS_CORRUPT;
  Image *image = reader->image;
  png_set_read_fn(png, reader, png_input);
  // 只保留解码所需块（包括 tRNS），避免展开文本和 ICC 元数据。
  png_set_keep_unknown_chunks(png, PNG_HANDLE_CHUNK_NEVER, NULL, -1);
  png_read_info(png, info);
  const uint32_t width = png_get_image_width(png, info);
  const uint32_t height = png_get_image_height(png, info);
  const int color = png_get_color_type(png, info);
  const bool interlaced = png_get_interlace_type(png, info) != PNG_INTERLACE_NONE;
  if (interlaced) image->info->decode_mode = SXD_DECODE_BOUNDED_FULL;
  image->info->width = width;
  image->info->height = height;
  image->info->has_alpha = (color & PNG_COLOR_MASK_ALPHA) ||
                           png_get_valid(png, info, PNG_INFO_tRNS);
  png_animation(reader);
  const SxdTileRequest *req = image->req;
  if (!req) return SXD_STATUS_OK;
  int status = prepare_tile(image);
  if (status != SXD_STATUS_OK) return status;
  const uint32_t rows = interlaced ? height : 1;
  SxdDecodedTile *tile = image->tile;
  if (!interlaced && !fits_work(image, width, 1, 4))
    return SXD_STATUS_LIMIT_EXCEEDED;
  if (!interlaced && !image->spec && req->sample_size > 1) {
    // 同时只保留一行源像素和一行目标累加值。longjmp 时由 decode_png 一并释放。
    const size_t bytes = sizeof(*reader->sums);
    if (!fits_work(image, tile->width, 1, bytes) ||
        tile->width * bytes > req->max_working_bytes - (uint64_t)width * 4)
      return SXD_STATUS_LIMIT_EXCEEDED;
    reader->sums = malloc(tile->width * bytes);
    if (!reader->sums) return SXD_STATUS_OUT_OF_MEMORY;
  }

  png_set_expand(png);
  png_set_scale_16(png);
  png_set_gray_to_rgb(png);
  if (!image->info->has_alpha) png_set_add_alpha(png, 65535, PNG_FILLER_AFTER);
  int passes = png_set_interlace_handling(png);
  png_read_update_info(png, info);
  const size_t stride = (size_t)width * 4;
  if (png_get_rowbytes(png, info) != stride) return SXD_STATUS_CORRUPT;
  reader->buffer = calloc(rows, stride);
  if (!reader->buffer) return SXD_STATUS_OUT_OF_MEMORY;

  if (interlaced) {
    for (int pass = 0; pass < passes; ++pass) {
      for (uint32_t y = 0; y < height; ++y) {
        if (cancelled(image)) return SXD_STATUS_CANCELLED;
        png_read_row(png, reader->buffer + y * stride, NULL);
      }
    }
    return copy_tile(image, reader->buffer);
  }
  uint32_t next = 0;
  SxdSamplePlan *plan = &image->plan;
  if (image->spec) sxd_start_scan(plan);
  for (uint32_t y = 0; image->spec ? plan->count : y < tile->height; ++y) {
    const uint32_t source_y = image->spec ? plan->blocks[0].y : req->y + y * req->sample_size;
    while (next <= source_y) {
      if (cancelled(image)) return SXD_STATUS_CANCELLED;
      png_read_row(png, next == source_y ? reader->buffer : NULL, NULL);
      ++next;
    }
    if (image->spec) {
      sxd_blit_scanline(plan, reader->buffer, 0, req->sample_size, tile->pixels);
    } else if (!reader->sums) {
      copy_row(image, reader->buffer, y);
    } else {
      const uint32_t sample = req->sample_size;
      const uint32_t lines = box_span(sample, height - source_y);
      memset(reader->sums, 0, tile->width * sizeof(*reader->sums));
      uint8_t *dst = tile->pixels + (size_t)y * tile->stride;
      for (uint32_t i = 0; i < lines; ++i) {
        if (i > 0) {
          if (cancelled(image)) return SXD_STATUS_CANCELLED;
          png_read_row(png, reader->buffer, NULL);
          ++next;
        }
        for (uint32_t x = 0; x < tile->width; ++x) {
          const uint32_t left = req->x + x * sample;
          const uint32_t cols = box_span(sample, width - left);
          add_box_row(reader->sums[x], reader->buffer + (size_t)left * 4, cols,
                      req->premultiply_alpha);
          if (i + 1 == lines)
            write_box(dst + (size_t)x * 4, reader->sums[x], lines * cols,
                      req->premultiply_alpha);
        }
      }
    }
  }
  return SXD_STATUS_OK;
}

static int decode_png(Image *image) {
  png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL,
                                          png_failure, png_notice);
  if (!png) return SXD_STATUS_OUT_OF_MEMORY;
  png_infop info = png_create_info_struct(png);
  PngReader reader = {.image = image};
  int status = info ? png_rows(&reader, png, info) : SXD_STATUS_OUT_OF_MEMORY;
  free(reader.sums);
  free(reader.buffer);
  png_destroy_read_struct(&png, &info, NULL);
  return status;
}
