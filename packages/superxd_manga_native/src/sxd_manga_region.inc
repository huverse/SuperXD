// WebP 与 JPEG 2000 的区域解码。所有坐标均以未缩放的画布为准。
#include <openjpeg.h>
#include <webp/decode.h>
#include <webp/demux.h>

static int webp_frame(Image *image, const WebPData *frame, uint32_t left,
                      uint32_t top) {
  WebPDecoderConfig config;
  if (!WebPInitDecoderConfig(&config)) return SXD_STATUS_UNSUPPORTED;
  WebPBitstreamFeatures *f = &config.input;
  if (WebPGetFeatures(frame->bytes, frame->size, f) != VP8_STATUS_OK ||
      f->has_animation || f->width <= 0 || f->height <= 0 ||
      left >= image->info->width || top >= image->info->height ||
      (uint32_t)f->width > image->info->width - left ||
      (uint32_t)f->height > image->info->height - top)
    return SXD_STATUS_CORRUPT;
  int status = prepare_tile(image);
  if (status != SXD_STATUS_OK) return status;
  const SxdTileRequest *req = image->req;
  SxdDecodedTile *tile = image->tile;
  const uint32_t step = req->sample_size;
  // 首帧可能只覆盖画布的一部分。未命中的像素与 WebPAnimDecoder 一样透明。
  if (image->info->is_animated) memset(tile->pixels, 0, tile->byte_length);
  const uint32_t dx = left > req->x ? (left - req->x + step - 1) / step : 0;
  const uint32_t dy = top > req->y ? (top - req->y + step - 1) / step : 0;
  const uint32_t x = req->x + dx * step, y = req->y + dy * step;
  uint32_t end_x = req->x + req->width, end_y = req->y + req->height;
  if (end_x > left + f->width) end_x = left + f->width;
  if (end_y > top + f->height) end_y = top + f->height;
  if (end_x <= x || end_y <= y) return SXD_STATUS_OK;
  const uint32_t width = (end_x - x + step - 1) / step;
  const uint32_t height = (end_y - y + step - 1) / step;
  // VP8L 即便区域输出也会暂存整帧。VP8 的压缩 alpha 还需要单独的平面。
  if ((f->format == 2 && !fits_work(image, f->width, f->height, 4)) ||
      (f->format == 1 && f->has_alpha &&
       !fits_work(image, f->width, f->height, 5)))
    return SXD_STATUS_LIMIT_EXCEEDED;
  // 仅有损 YUV420 会把裁剪起点向下取偶数。显式保留前缀，避免奇数坐标越界或错位。
  const uint32_t pad_x = f->format == 1 ? (x - left) & 1 : 0;
  const uint32_t pad_y = f->format == 1 ? (y - top) & 1 : 0;
  WebPDecoderOptions *o = &config.options;
  o->use_cropping = 1;
  o->crop_left = x - left - pad_x;
  o->crop_top = y - top - pad_y;
  o->crop_width = end_x - x + pad_x;
  o->crop_height = end_y - y + pad_y;
  // 原尺寸下避免 WebP 缩放器针对透明像素做一次有损的预乘及反预乘。
  o->use_scaling = step > 1;
  o->scaled_width = width + pad_x;
  o->scaled_height = height + pad_y;
  config.output.colorspace = req->premultiply_alpha ? MODE_rgbA : MODE_RGBA;
  const size_t offset = (size_t)dy * tile->stride + (size_t)dx * 4;
  uint8_t *dst = tile->pixels + offset;
  if (!pad_x && !pad_y) {
    config.output.is_external_memory = 1;
    config.output.u.RGBA.rgba = dst;
    config.output.u.RGBA.stride = (int)tile->stride;
    config.output.u.RGBA.size = tile->byte_length - offset;
  } else if (!fits_work(image, o->scaled_width, o->scaled_height, 4)) {
    return SXD_STATUS_LIMIT_EXCEEDED;
  }
  if (cancelled(image)) return SXD_STATUS_CANCELLED;
  VP8StatusCode code = WebPDecode(frame->bytes, frame->size, &config);
  if (code != VP8_STATUS_OK) {
    status = code == VP8_STATUS_OUT_OF_MEMORY ? SXD_STATUS_OUT_OF_MEMORY
                                             : SXD_STATUS_CORRUPT;
  } else if (pad_x || pad_y) {
    WebPRGBABuffer *buf = &config.output.u.RGBA;
    for (uint32_t i = 0; i < height; ++i) {
      if (cancelled(image)) {
        status = SXD_STATUS_CANCELLED;
        break;
      }
      const uint8_t *src = buf->rgba + (size_t)(i + pad_y) * buf->stride;
      memcpy(dst + (size_t)i * tile->stride, src + 4 * pad_x, 4 * width);
    }
  }
  WebPFreeDecBuffer(&config.output);
  return status;
}

static int decode_webp(Image *image) {
  WebPBitstreamFeatures f;
  if (WebPGetFeatures(image->data, image->len, &f) != VP8_STATUS_OK ||
      f.width <= 0 || f.height <= 0)
    return SXD_STATUS_CORRUPT;
  SxdImageInfo *info = image->info;
  info->width = f.width;
  info->height = f.height;
  info->is_animated = f.has_animation;
  info->has_alpha = f.has_alpha;
  WebPData data = {image->data, image->len};
  if (!f.has_animation)
    return image->req ? webp_frame(image, &data, 0, 0) : SXD_STATUS_OK;
  WebPDemuxer *demux = WebPDemux(&data);
  if (!demux) return SXD_STATUS_CORRUPT;
  int status = SXD_STATUS_CORRUPT;
  WebPIterator it;
  info->frame_count = WebPDemuxGetI(demux, WEBP_FF_FRAME_COUNT);
  if (info->frame_count && WebPDemuxGetFrame(demux, 1, &it)) {
    info->has_alpha |= it.has_alpha || it.width != f.width || it.height != f.height;
    status = image->req ? webp_frame(image, &it.fragment, it.x_offset, it.y_offset)
                        : SXD_STATUS_OK;
    WebPDemuxReleaseIterator(&it);
  }
  WebPDemuxDelete(demux);
  return status;
}

typedef struct {
  const Image *image;
  size_t pos;
} Jp2Input;

static OPJ_SIZE_T jp2_read(void *buffer, OPJ_SIZE_T count, void *user) {
  Jp2Input *input = user;
  size_t left = input->image->len - input->pos;
  if (!left || cancelled(input->image)) return (OPJ_SIZE_T)-1;
  if (count > left) count = left;
  memcpy(buffer, input->image->data + input->pos, count);
  input->pos += count;
  return count;
}

static OPJ_OFF_T jp2_skip(OPJ_OFF_T bytes, void *user) {
  Jp2Input *input = user;
  if (bytes < 0 || (uint64_t)bytes > input->image->len - input->pos) return -1;
  input->pos += (size_t)bytes;
  return bytes;
}

static OPJ_BOOL jp2_seek(OPJ_OFF_T pos, void *user) {
  Jp2Input *input = user;
  if (pos < 0 || (uint64_t)pos > input->image->len) return OPJ_FALSE;
  input->pos = (size_t)pos;
  return OPJ_TRUE;
}

static uint32_t jp2_u32(const uint8_t *p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
         ((uint32_t)p[2] << 8) | p[3];
}

typedef struct {
  const uint8_t *stream;
  size_t length;
  uint32_t palette_channels;
} Jp2Layout;

// 只查看顶层与 jp2h 子盒。调色板会让 OpenJPEG 在归一化颜色前额外展开像素平面。
static int jp2_boxes(const Image *image, const uint8_t *p, size_t left,
                     Jp2Layout *layout, bool root) {
  while (left) {
    if (left < 8) return SXD_STATUS_CORRUPT;
    if (cancelled(image)) return SXD_STATUS_CANCELLED;
    const uint32_t size = jp2_u32(p);
    const size_t header = size == 1 ? 16 : 8;
    if (left < header) return SXD_STATUS_CORRUPT;
    uint64_t length = size ? size : left;
    if (size == 1) length = ((uint64_t)jp2_u32(p + 8) << 32) | jp2_u32(p + 12);
    if (length < header || length > left) return SXD_STATUS_CORRUPT;
    const size_t len = (size_t)length - header;
    if (root && !memcmp(p + 4, "jp2c", 4)) {
      layout->stream = p + header;
      layout->length = len;
      return SXD_STATUS_OK;
    }
    if (root && !memcmp(p + 4, "jp2h", 4)) {
      int status = jp2_boxes(image, p + header, len, layout, false);
      if (status != SXD_STATUS_OK) return status;
    } else if (!memcmp(p + 4, "pclr", 4)) {
      if (len < 3) return SXD_STATUS_CORRUPT;
      layout->palette_channels = p[header + 2];
      if (layout->palette_channels > 4) return SXD_STATUS_UNSUPPORTED;
    }
    p += (size_t)length;
    left -= (size_t)length;
  }
  return root ? SXD_STATUS_CORRUPT : SXD_STATUS_OK;
}

// OpenJPEG 在 read_header 阶段就为所有源瓦片和通道创建对象，先检查 SIZ。
static int jp2_check_grid(const Jp2Layout *layout) {
  const uint8_t *p = layout->stream;
  if (layout->length < 42 || memcmp(p, "\xff\x4f\xff\x51", 4))
    return SXD_STATUS_CORRUPT;
  const uint32_t channels = (p[40] << 8) | p[41];
  if (!channels || channels > 4) return SXD_STATUS_UNSUPPORTED;
  const uint32_t w = jp2_u32(p + 8), h = jp2_u32(p + 12);
  const uint32_t tw = jp2_u32(p + 24), th = jp2_u32(p + 28);
  const uint32_t tx = jp2_u32(p + 32), ty = jp2_u32(p + 36);
  if (w <= tx || h <= ty || !tw || !th) return SXD_STATUS_CORRUPT;
  const uint64_t cols = 1 + (w - tx - 1) / tw;
  const uint64_t rows = 1 + (h - ty - 1) / th;
  if (w > INT32_MAX || h > INT32_MAX || rows * cols > 4096)
    return SXD_STATUS_LIMIT_EXCEEDED;
  return SXD_STATUS_OK;
}

static uint8_t jp2_clamp(int v) {
  return v <= 0 ? 0 : v >= 255 ? 255 : (uint8_t)v;
}

static uint8_t jp2_sample(const opj_image_comp_t *c, uint32_t x, uint32_t y) {
  // 分量原点按缩减因子向上取整，位置仍在 JPEG 2000 参考网格上。
  const uint32_t grid = 1u << c->factor;
  const uint32_t x0 = (c->x0 + grid - 1) / grid;
  const uint32_t y0 = (c->y0 + grid - 1) / grid;
  x = x / grid / c->dx;
  y = y / grid / c->dy;
  x = x > x0 ? x - x0 : 0;
  y = y > y0 ? y - y0 : 0;
  if (x >= c->w) x = c->w - 1;
  if (y >= c->h) y = c->h - 1;
  int64_t value = c->data[(size_t)y * c->w + x];
  const uint32_t max = (1u << c->prec) - 1;
  if (c->sgnd) value += (max + 1) / 2;
  return value <= 0 ? 0 : value >= max ? 255 : (uint8_t)((value * 255 + max / 2) / max);
}

static int jp2_pixels(Image *image, const opj_image_t *frame,
                      uint32_t start_x, uint32_t start_y) {
  const opj_image_comp_t *planes = frame->comps;
  if (frame->numcomps < 1 || frame->numcomps > 4) return SXD_STATUS_UNSUPPORTED;
  for (uint32_t c = 0; c < frame->numcomps; ++c) {
    const opj_image_comp_t *p = &planes[c];
    if (!p->data || !p->w || !p->h || !p->dx || !p->dy ||
        p->prec < 1 || p->prec > 16 || p->factor > 3 ||
        (uint64_t)p->w * p->h > PTRDIFF_MAX / 4)
      return SXD_STATUS_CORRUPT;
  }
  const bool gray = frame->numcomps < 3;
  const bool cmyk = frame->color_space == OPJ_CLRSPC_CMYK;
  const bool associated = !cmyk && (frame->numcomps == 2 || frame->numcomps == 4) &&
                          planes[frame->numcomps - 1].alpha == 2;
  const bool sycc = frame->color_space == OPJ_CLRSPC_SYCC ||
                    frame->color_space == OPJ_CLRSPC_EYCC;
  if (cmyk && frame->numcomps != 4) return SXD_STATUS_CORRUPT;
  const SxdDecodedTile *tile = image->tile;
  for (uint32_t row = 0; row < tile->height; ++row) {
    if (cancelled(image)) return SXD_STATUS_CANCELLED;
    uint8_t *dst = tile->pixels + (size_t)row * tile->stride;
    for (uint32_t col = 0; col < tile->width; ++col) {
      const uint32_t x = start_x + col * image->req->sample_size;
      const uint32_t y = start_y + row * image->req->sample_size;
      uint8_t *rgba = dst + (size_t)col * 4;
      rgba[0] = jp2_sample(planes, x, y);
      rgba[1] = gray ? rgba[0] : jp2_sample(planes + 1, x, y);
      rgba[2] = gray ? rgba[0] : jp2_sample(planes + 2, x, y);
      rgba[3] = 255;
      if (sycc && !gray) {
        int luma = rgba[0], cb = rgba[1] - 128, cr = rgba[2] - 128;
        rgba[0] = jp2_clamp(luma + 1402 * cr / 1000);
        rgba[1] = jp2_clamp(luma - (344 * cb + 714 * cr) / 1000);
        rgba[2] = jp2_clamp(luma + 1772 * cb / 1000);
      }
      if (cmyk) {
        int black = jp2_sample(planes + 3, x, y);
        for (int i = 0; i < 3; ++i) rgba[i] = (255 - rgba[i]) * (255 - black) / 255;
      } else if (frame->numcomps == 2 || frame->numcomps == 4) {
        rgba[3] = jp2_sample(planes + frame->numcomps - 1, x, y);
        if (associated && !image->req->premultiply_alpha) {
          const int a = rgba[3];
          for (int c = 0; c < 3; ++c)
            rgba[c] = a ? jp2_clamp((rgba[c] * 255 + a / 2) / a) : 0;
        }
      }
    }
    if (!associated && image->req->premultiply_alpha) premultiply_row(dst, tile->width);
  }
  return SXD_STATUS_OK;
}

// 扩展到对应分量的采样网格，保证 1×1 瓦片在奇数原点或色度子采样时仍有像素。
static void jp2_align(uint32_t *start, uint32_t *end, uint32_t min,
                      uint32_t max, uint32_t step) {
  uint32_t first = *start - *start % step;
  if (first < min) first = min;
  const uint32_t next = (first + step - 1) / step * step;
  *start = first;
  if (*end <= next) *end = next < max ? next + 1 : max;
}

static int jp2_decode_area(Image *image, opj_codec_t *codec,
                           opj_stream_t *stream, opj_image_t *frame,
                           uint32_t palette_channels) {
  SxdImageInfo *info = image->info;
  info->width = frame->x1 - frame->x0;
  info->height = frame->y1 - frame->y0;
  const uint32_t channels = palette_channels ? palette_channels : frame->numcomps;
  info->has_alpha = channels == 2 || (channels == 4 && frame->color_space != OPJ_CLRSPC_CMYK);
  const SxdTileRequest *req = image->req;
  if (!req) return SXD_STATUS_OK;
  int status = prepare_tile(image);
  if (status != SXD_STATUS_OK) return status;
  // 读完头后才知道最少的小波层数。用 OpenJPEG 的 setter 调整 cp_reduce，
  // 层数不足的图按可用层解码区域，剩余倍数在拷贝到 RGBA 时采样。
  uint32_t reduce = 0;
  while ((1u << reduce) < req->sample_size) ++reduce;
  const uint32_t x = frame->x0 + req->x, y = frame->y0 + req->y;
  for (;;) {
    if (opj_set_decoded_resolution_factor(codec, reduce)) break;
    if (!reduce) return SXD_STATUS_CORRUPT;
    --reduce;
  }
  const uint32_t step = 1u << reduce;
  uint32_t x0 = x, y0 = y, x1 = x + req->width, y1 = y + req->height;
  for (uint32_t i = 0; i < frame->numcomps; ++i) {
    const opj_image_comp_t *c = &frame->comps[i];
    if (!c->dx || !c->dy || c->dx > 255 || c->dy > 255 ||
        c->prec < 1 || c->prec > 16)
      return SXD_STATUS_UNSUPPORTED;
    jp2_align(&x0, &x1, frame->x0, frame->x1, step * c->dx);
    jp2_align(&y0, &y1, frame->y0, frame->y1, step * c->dy);
  }
  if (!opj_set_decode_area(codec, frame, (int32_t)x0, (int32_t)y0,
                           (int32_t)x1, (int32_t)y1))
    return SXD_STATUS_CORRUPT;
  const uint32_t width = 1 + (x1 - x0 - 1) / step;
  const uint32_t height = 1 + (y1 - y0 - 1) / step;
  const uint32_t bytes = (frame->numcomps + palette_channels) * sizeof(OPJ_INT32);
  if (!fits_work(image, width, height, bytes))
    return SXD_STATUS_LIMIT_EXCEEDED;
  if (cancelled(image)) return SXD_STATUS_CANCELLED;
  if (!opj_decode(codec, stream, frame) || !opj_end_decompress(codec, stream))
    return SXD_STATUS_CORRUPT;
  return jp2_pixels(image, frame, x, y);
}

static int decode_jp2(Image *image) {
  const bool boxed = image->data[0] != 0xff;
  Jp2Layout layout = {image->data, image->len, 0};
  if (boxed) {
    int result = jp2_boxes(image, image->data, image->len, &layout, true);
    if (result != SXD_STATUS_OK) return result;
  }
  int status = jp2_check_grid(&layout);
  if (status != SXD_STATUS_OK) return status;
  Jp2Input input = {image, 0};
  opj_stream_t *stream = opj_stream_create(16384, OPJ_TRUE);
  if (!stream) return SXD_STATUS_OUT_OF_MEMORY;
  opj_stream_set_user_data(stream, &input, NULL);
  opj_stream_set_user_data_length(stream, image->len);
  opj_stream_set_read_function(stream, jp2_read);
  opj_stream_set_skip_function(stream, jp2_skip);
  opj_stream_set_seek_function(stream, jp2_seek);
  opj_codec_t *codec = opj_create_decompress(boxed ? OPJ_CODEC_JP2 : OPJ_CODEC_J2K);
  opj_image_t *frame = NULL;
  status = SXD_STATUS_OUT_OF_MEMORY;
  if (codec) {
    opj_dparameters_t params;
    opj_set_default_decoder_parameters(&params);
    status = SXD_STATUS_CORRUPT;
    if (opj_setup_decoder(codec, &params) &&
        opj_read_header(stream, codec, &frame) && frame)
      status = jp2_decode_area(image, codec, stream, frame, layout.palette_channels);
    opj_destroy_codec(codec);
  }
  if (frame) opj_image_destroy(frame);
  opj_stream_destroy(stream);
  return cancelled(image) ? SXD_STATUS_CANCELLED : status;
}
