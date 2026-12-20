# superxd_manga_native 漫画原生引擎

- 纯 Dart 与 FFI，应用接线在 lib/local/manga_native_adapter.dart。来源、升级、离线缓存和内存边界见包内 README.md。
- lib/superxd_manga_native.dart 提供同步 MangaNativeBridge 和可取消的 MangaNativeWorker。lib/src/bindings.dart 定义 C ABI 映射，lib/src/types.dart 定义状态、格式、限额与瓦片类型。
- SOURCES_UPSTREAM.json 与 SOURCES_SHA256SUMS 锁定来源和摘要。hook/build.dart 负责验证、缓存、解包及两阶段构建，依赖登记覆盖两份清单与 src 全部源码。
- src/CMakeLists.txt 裁剪静态依赖并生成动态库。src/sxd_manga_native.h 定义公开 ABI 和内存所有权。src/sxd_manga_archive.c 实现受限归档读取、CBZ 写入与取消标志，普通 ZIP 逐项校验中央目录后只读取目标页并复核长度和 CRC，兼容路径使用 libarchive。
- src/sxd_manga_image.c 负责格式识别、瓦片边界、预算及 AVIF 和 JPEG XL。sxd_manga_scanlines.inc 负责 JPEG 与 PNG，sxd_manga_region.inc 负责 WebP 与 JPEG 2000。
- 普通整帧及 PNG 扫描行缩小时按原图边界做区域平均。预乘输出按透明度加权，行累加器计入工作区。原尺寸和分块重组保留精确映射。

- src/sxd_manga_descramble.c 与 src/sxd_manga_descramble.h 校验分块、生成置换并规划命中样点。JPEG 与 PNG 共用逐行扫描，WebP 与 JPEG 2000 分区合批，整帧格式沿用工作区上限。两种输入均支持 MangaNativeDescrambleSpec。

# 验证

- 在包目录运行 dart analyze 和 README.md 中的离线清单校验。应用侧用例见 test/manga_native_test.dart、test/about_page_test.dart 与 test/legal_page_test.dart。
- test/manga_archive_filters_test.dart 用压缩 TAR 样本验证 gzip、bzip2、xz、lzma、lz4 与 zstd 过滤器。
- 根目录两项全局守护照常运行。CI 对包内改动触发 iOS 构建与模拟器冒烟，以及鸿蒙工作流。
