#ifndef SXD_MANGA_DESCRAMBLE_H
#define SXD_MANGA_DESCRAMBLE_H

#include "sxd_manga_native.h"

// 一个与采样网格相交的源矩形。源端沿 x/y 递增，输出端以有符号字节步长表示变换。
typedef struct {
  uint32_t x, y, columns, rows;
  ptrdiff_t offset, dx, dy;
} SxdSampleBlock;

typedef struct {
  SxdSampleBlock *blocks;
  uint32_t count, left, right;
  size_t bytes;
} SxdSamplePlan;

// 调用前先校验目标矩形和输出总字节数。调用方始终负责 free(plan->blocks)。
int sxd_plan_samples(SxdSamplePlan *plan, const SxdDescrambleSpec *spec,
                     const SxdImageInfo *info, const SxdTileRequest *req,
                     uint32_t stride, const int32_t *cancel_flag);

// 顺序解码时 blocks[0].y 即下一个需要的源行，每次消费该行的所有片段。
void sxd_start_scan(SxdSamplePlan *plan);
void sxd_blit_scanline(SxdSamplePlan *plan, const uint8_t *row, uint32_t left,
                        uint32_t sample, uint8_t *pixels);

// 区域解码按相邻源矩形合批，临时区域和解码器共用剩余工作预算。
typedef int (*SxdReadRegion)(void *context, const SxdTileRequest *request,
                             SxdDecodedTile *tile);
int sxd_blit_regions(const SxdSamplePlan *plan, const SxdTileRequest *req,
                     const SxdImageInfo *info,
                     const int32_t *cancel_flag, uint8_t *pixels,
                     SxdReadRegion read_region, void *context);

#endif
