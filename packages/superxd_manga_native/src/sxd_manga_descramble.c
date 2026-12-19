#include "sxd_manga_descramble.h"

#include <stdlib.h>
#include <string.h>

#define MAX_BLOCKS 4096u

typedef struct {
  uint32_t rows, cols, tile_w, tile_h, width, height;
} Grid;

static int grid_shape(Grid *grid, const SxdDescrambleSpec *s,
                      const SxdImageInfo *info) {
  if (s->mode > 3 || s->mapping > 1 || s->remainder > 1 || s->algorithm > 4)
    return SXD_STATUS_INVALID_ARGUMENT;
  uint32_t rows = s->rows, cols = s->cols;
  uint32_t w = s->tile_width, h = s->tile_height;
  if (s->mode == 1) {
    if (!w || !h || rows || cols) return SXD_STATUS_INVALID_ARGUMENT;
    rows = info->height / h;
    cols = info->width / w;
  } else {
    if (w || h || !rows || !cols || (s->mode == 2 && cols != 1) ||
        (s->mode == 3 && rows != 1))
      return SXD_STATUS_INVALID_ARGUMENT;
    w = info->width / cols;
    h = info->height / rows;
  }
  if (!w || !h || !rows || !cols || rows > MAX_BLOCKS / cols)
    return SXD_STATUS_INVALID_ARGUMENT;
  const uint32_t count = rows * cols;
  if (s->algorithm ? (s->order_count || s->order)
                   : (!s->order || s->order_count != count || s->seed))
    return SXD_STATUS_INVALID_ARGUMENT;
  if ((s->transform_count && !s->transforms) ||
      (s->transform_count > 1 && s->transform_count != count))
    return SXD_STATUS_INVALID_ARGUMENT;
  for (uint32_t i = 0; i < s->transform_count; ++i)
    if (s->transforms[i] > 5) return SXD_STATUS_INVALID_ARGUMENT;
  *grid = (Grid){rows, cols, w, h, s->remainder ? info->width : w * cols,
                 s->remainder ? info->height : h * rows};
  return SXD_STATUS_OK;
}

// 使用固定 32 位无符号运算。Fisher–Yates 自末项向前，每次取 next % (i + 1)。
static uint32_t next_random(uint32_t *state, uint32_t algorithm) {
  if (algorithm == 2) {
    uint32_t x = *state ? *state : 1;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    return *state = x;
  }
  if (algorithm == 3) {
    uint32_t x = (*state += 0x6d2b79f5u);
    x = (x ^ (x >> 15)) * (x | 1u);
    x ^= x + (x ^ (x >> 7)) * (x | 61u);
    return x ^ (x >> 14);
  }
  return *state = *state * 1664525u + 1013904223u;
}

// 生成源块到目标块的唯一映射。显式置换先检查范围和重复项，不能截断后再验证。
static int permutation(const SxdDescrambleSpec *s, uint32_t count,
                       uint16_t *dest) {
  uint16_t *order = dest + count;
  if (s->algorithm) {
    for (uint32_t i = 0; i < count; ++i) order[i] = (uint16_t)i;
    uint32_t state = s->seed;
    for (uint32_t i = count - 1; i; --i) {
      uint32_t j = next_random(&state, s->algorithm) % (i + 1);
      uint16_t value = order[j];
      order[j] = order[i];
      order[i] = value;
    }
  } else {
    memset(dest, 0, count * sizeof(*dest));
    for (uint32_t i = 0; i < count; ++i) {
      uint32_t index = s->order[i];
      if (index >= count || dest[index]) return SXD_STATUS_INVALID_ARGUMENT;
      dest[index] = 1;
      order[i] = (uint16_t)index;
    }
  }
  for (uint32_t i = 0; i < count; ++i) {
    if (s->mapping) dest[i] = order[i];
    else dest[order[i]] = (uint16_t)i;
  }
  return SXD_STATUS_OK;
}

// 给出第一个大于等于 edge 的样点下标，end 是原图上的开区间右端。
static uint32_t sample_index(uint32_t edge, uint32_t origin, uint32_t end,
                             uint32_t step) {
  if (edge > end) edge = end;
  return edge <= origin ? 0 : 1 + (edge - origin - 1) / step;
}

typedef struct {
  const SxdTileRequest *req;
  SxdSamplePlan *plan;
  uint32_t stride;
} Layout;

static void intersect(const Layout *layout, uint32_t x, uint32_t y, uint32_t w,
                      uint32_t h, uint32_t src_x, uint32_t src_y, uint32_t t) {
  const SxdTileRequest *req = layout->req;
  if (x >= req->x + req->width || y >= req->y + req->height ||
      x + w <= req->x || y + h <= req->y)
    return;
  const uint32_t step = req->sample_size;
  uint32_t x0 = sample_index(x, req->x, req->x + req->width, step);
  uint32_t x1 = sample_index(x + w, req->x, req->x + req->width, step);
  uint32_t y0 = sample_index(y, req->y, req->y + req->height, step);
  uint32_t y1 = sample_index(y + h, req->y, req->y + req->height, step);
  if (x0 == x1 || y0 == y1) return;
  SxdSamplePlan *plan = layout->plan;
  // 首遍只计与样点相交的块，窄瓦片无须为整页的所有块分配描述符。
  uint32_t index = plan->count++;
  if (!plan->blocks) return;
  uint32_t columns = x1 - x0, rows = y1 - y0;
  const bool swap = t == 3 || t == 5;
  const bool reverse_x = t == 1 || t == 3 || t == 4;
  const bool reverse_y = t == 2 || t == 4 || t == 5;
  const uint32_t first_x = reverse_x ? x1 - 1 : x0;
  const uint32_t first_y = reverse_y ? y1 - 1 : y0;
  uint32_t u = req->x + first_x * step - x;
  uint32_t v = req->y + first_y * step - y;
  if (reverse_x) u = w - 1 - u;
  if (reverse_y) v = h - 1 - v;
  ptrdiff_t dx = reverse_x ? -4 : 4;
  ptrdiff_t dy = reverse_y ? -(ptrdiff_t)layout->stride : (ptrdiff_t)layout->stride;
  SxdSampleBlock *b = &plan->blocks[index];
  *b = (SxdSampleBlock){
      .x = src_x + (swap ? v : u), .y = src_y + (swap ? u : v),
      .columns = swap ? rows : columns, .rows = swap ? columns : rows,
      .offset = (ptrdiff_t)first_y * (ptrdiff_t)layout->stride + (ptrdiff_t)first_x * 4,
      .dx = swap ? dy : dx, .dy = swap ? dx : dy};
  if (b->x < plan->left) plan->left = b->x;
  uint32_t right = b->x + (b->columns - 1) * step + 1;
  if (right > plan->right) plan->right = right;
}

// includeInLast 的余量跟随逻辑末块移动。例如最后一条较长，换到首位后
// 后面的源条带都随之平移。先按行、再按列尝试铺满，不能无损铺满就拒绝。
static bool place(const Grid *g, const SxdDescrambleSpec *s,
                  const uint16_t *dest, const Layout *layout, bool vertical) {
  uint32_t across = vertical ? g->height : g->width;
  uint32_t down = vertical ? g->width : g->height;
  uint32_t u = 0, v = 0, band = 0;
  for (uint32_t k = 0; k < g->rows * g->cols; ++k) {
    uint32_t src = vertical ? (k % g->rows) * g->cols + k / g->rows : k;
    uint32_t d = dest[src];
    uint32_t col = d % g->cols, row = d / g->cols;
    uint32_t x = col * g->tile_w, y = row * g->tile_h;
    uint32_t w = col + 1 == g->cols ? g->width - x : g->tile_w;
    uint32_t h = row + 1 == g->rows ? g->height - y : g->tile_h;
    uint32_t t = s->transform_count ? s->transforms[s->transform_count == 1 ? 0 : d] : 0;
    bool swap = vertical != (t == 3 || t == 5);
    uint32_t a = swap ? h : w, b = swap ? w : h;
    if (u == 0) band = b;
    if (a > across - u || b != band || b > down - v) return false;
    intersect(layout, x, y, w, h, vertical ? v : u, vertical ? u : v, t);
    u += a;
    if (u == across) {
      u = 0;
      v += band;
    }
  }
  return u == 0 && v == down;
}

static void trailing(const Grid *g, const SxdImageInfo *info, const Layout *layout) {
  intersect(layout, g->width, 0, info->width - g->width, g->height, g->width, 0, 0);
  intersect(layout, 0, g->height, info->width, info->height - g->height, 0, g->height, 0);
}

int sxd_plan_samples(SxdSamplePlan *plan, const SxdDescrambleSpec *spec,
                     const SxdImageInfo *info, const SxdTileRequest *req,
                     uint32_t stride, const int32_t *cancel_flag) {
  Grid grid;
  int status = grid_shape(&grid, spec, info);
  if (status != SXD_STATUS_OK) return status;
  const uint32_t count = grid.rows * grid.cols;
  const size_t scratch = count * 2 * sizeof(uint16_t);
  if (scratch > req->max_working_bytes) return SXD_STATUS_LIMIT_EXCEEDED;
  uint16_t *dest = malloc(scratch);
  if (!dest) return SXD_STATUS_OUT_OF_MEMORY;
  status = permutation(spec, count, dest);
  if (status != SXD_STATUS_OK) goto done;
  const Layout layout = {req, plan, stride};
  bool vertical = false;
  if (!place(&grid, spec, dest, &layout, false)) {
    plan->count = 0;
    vertical = true;
    if (!place(&grid, spec, dest, &layout, true)) {
      status = SXD_STATUS_INVALID_ARGUMENT;
      goto done;
    }
  }
  trailing(&grid, info, &layout);
  plan->bytes = plan->count * sizeof(SxdSampleBlock);
  if (!plan->count || plan->bytes > req->max_working_bytes - scratch) {
    status = SXD_STATUS_LIMIT_EXCEEDED;
    goto done;
  }
  if (sxd_manga_cancelled(cancel_flag)) {
    status = SXD_STATUS_CANCELLED;
    goto done;
  }
  plan->blocks = malloc(plan->bytes);
  if (!plan->blocks) {
    status = SXD_STATUS_OUT_OF_MEMORY;
    goto done;
  }
  plan->left = UINT32_MAX;
  plan->count = 0;
  place(&grid, spec, dest, &layout, vertical);
  trailing(&grid, info, &layout);
done:
  free(dest);
  return status;
}

static void blit_row(const SxdSampleBlock *b, const uint8_t *src, uint32_t step,
                     uint8_t *pixels) {
  uint8_t *dst = pixels + b->offset;
  if (step == 1 && b->dx == 4) {
    memcpy(dst, src, (size_t)b->columns * 4);
  } else {
    for (uint32_t x = 0; x < b->columns; ++x)
      memcpy(dst + (ptrdiff_t)x * b->dx, src + (size_t)x * step * 4, 4);
  }
}

// 按下一个命中行维护小根堆。不分配按图高增长的行索引，不在每一行遍历所有块。
static void sift(SxdSamplePlan *plan, uint32_t i) {
  SxdSampleBlock *items = plan->blocks;
  SxdSampleBlock value = items[i];
  for (uint32_t child = i * 2 + 1; child < plan->count; child = i * 2 + 1) {
    if (child + 1 < plan->count && items[child + 1].y < items[child].y) ++child;
    if (value.y <= items[child].y) break;
    items[i] = items[child];
    i = child;
  }
  items[i] = value;
}

void sxd_start_scan(SxdSamplePlan *plan) {
  for (uint32_t i = plan->count / 2; i; --i) sift(plan, i - 1);
}

void sxd_blit_scanline(SxdSamplePlan *plan, const uint8_t *row, uint32_t left,
                        uint32_t sample, uint8_t *pixels) {
  SxdSampleBlock *b = plan->blocks;
  const uint32_t y = b->y;
  do {
    blit_row(b, row + (size_t)(b->x - left) * 4, sample, pixels);
    if (--b->rows) {
      b->y += sample;
      b->offset += b->dy;
    } else {
      *b = plan->blocks[--plan->count];
    }
    if (plan->count) sift(plan, 0);
  } while (plan->count && b->y == y);
}

// WebP/JP2 按源区域分批。保留额外空间给缩放对齐、分量平面和解码器。
// 源图矩形内按原始分辨率解码，在写入目标像素时才遵循采样网格。
typedef struct {
  uint32_t left, top, right, bottom;
} Bounds;

static Bounds bounds(const SxdSampleBlock *b, uint32_t step) {
  return (Bounds){b->x, b->y, b->x + (b->columns - 1) * step + 1,
                  b->y + (b->rows - 1) * step + 1};
}

static uint64_t area(Bounds box) {
  return (uint64_t)(box.right - box.left) * (box.bottom - box.top);
}

static int read_blocks(const SxdSampleBlock *blocks, uint32_t count, Bounds box,
                       const SxdTileRequest *req, const SxdImageInfo *info,
                       const int32_t *cancel_flag, uint8_t *pixels,
                       SxdReadRegion read_region, void *context) {
  if (sxd_manga_cancelled(cancel_flag)) return SXD_STATUS_CANCELLED;
  const uint32_t step = req->sample_size;
  // VP8 的 4:2:0 插值需要两侧相邻色度样点，保留边界避免细条块接缝。
  if (info->format == SXD_FORMAT_WEBP) {
    box.left = box.left > 2 ? box.left - 2 : 0;
    box.top = box.top > 2 ? box.top - 2 : 0;
    box.right = info->width - box.right > 2 ? box.right + 2 : info->width;
    box.bottom = info->height - box.bottom > 2 ? box.bottom + 2 : info->height;
  }
  if (area(box) > req->max_working_bytes / 4) return SXD_STATUS_LIMIT_EXCEEDED;
  const uint64_t bytes = area(box) * 4;
  SxdTileRequest part = {box.left, box.top, box.right - box.left,
                         box.bottom - box.top, 1, 0, bytes,
                         req->max_working_bytes - bytes};
  SxdDecodedTile region = {0};
  int status = read_region(context, &part, &region);
  if (status == SXD_STATUS_OK) {
    for (uint32_t i = 0; i < count; ++i) {
      SxdSampleBlock b = blocks[i];
      for (uint32_t y = 0; y < b.rows; ++y) {
        if (sxd_manga_cancelled(cancel_flag)) {
          status = SXD_STATUS_CANCELLED;
          goto done;
        }
        const uint8_t *row = region.pixels + (size_t)(b.y - box.top + y * step) *
                             region.stride + (size_t)(b.x - box.left) * 4;
        blit_row(&b, row, step, pixels);
        if (y + 1 < b.rows) b.offset += b.dy;
      }
    }
  }
done:
  free(region.pixels);
  return status;
}

int sxd_blit_regions(const SxdSamplePlan *plan, const SxdTileRequest *req,
                     const SxdImageInfo *info,
                     const int32_t *cancel_flag, uint8_t *pixels,
                     SxdReadRegion read_region, void *context) {
  const uint32_t step = req->sample_size;
  // JP2 最多四通道与四个调色板平面，均为 int32，另留 RGBA 和分量对齐。
  // WebP 只需 RGBA 及奇数起点的对齐副本。整帧 alpha、VP8L 另由解码器检查。
  const uint64_t limit = req->max_working_bytes / (info->format == SXD_FORMAT_JP2 ? 40 : 12);
  uint32_t calls = 0;
  for (uint32_t i = 0; i < plan->count;) {
    const SxdSampleBlock *b = &plan->blocks[i];
    Bounds box = bounds(b, step);
    if (area(box) > limit) {
      uint64_t lines = limit / (box.right - box.left);
      if (!lines) return SXD_STATUS_LIMIT_EXCEEDED;
      uint32_t max_rows = (uint32_t)(1 + (lines - 1) / step);
      SxdSampleBlock part = *b;
      for (uint32_t j = 0; j < b->rows; j += part.rows) {
        if (++calls > MAX_BLOCKS + 2) return SXD_STATUS_LIMIT_EXCEEDED;
        part.y = b->y + j * step;
        part.offset = b->offset + (ptrdiff_t)j * b->dy;
        part.rows = b->rows - j < max_rows ? b->rows - j : max_rows;
        int status = read_blocks(&part, 1, bounds(&part, step), req, info, cancel_flag,
                                 pixels, read_region, context);
        if (status != SXD_STATUS_OK) return status;
      }
      ++i;
      continue;
    }
    uint32_t end = i + 1;
    uint64_t used = area(box);
    while (end < plan->count) {
      Bounds next = bounds(&plan->blocks[end], step);
      Bounds joined = {next.left < box.left ? next.left : box.left,
                       next.top < box.top ? next.top : box.top,
                       next.right > box.right ? next.right : box.right,
                       next.bottom > box.bottom ? next.bottom : box.bottom};
      used += area(next);
      if (area(joined) > limit || area(joined) > 2 * used) break;
      box = joined;
      ++end;
    }
    if (++calls > MAX_BLOCKS + 2) return SXD_STATUS_LIMIT_EXCEEDED;
    int status = read_blocks(b, end - i, box, req, info, cancel_flag, pixels,
                             read_region, context);
    if (status != SXD_STATUS_OK) return status;
    i = end;
  }
  return SXD_STATUS_OK;
}
