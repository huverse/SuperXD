# superxd_manga_native

SuperXD 通过 path 依赖接入的纯 Dart FFI 包，提供本机归档读写、图像探测和瓦片解码。构建时按需下载源码，应用运行时只访问宿主提供的文件或内存。包内不依赖 Flutter。

# 构建与离线复用

1. 开发机准备 tar、CMake、C/C++ 编译器及对应平台工具链。在包目录运行 PUB_HOSTED_URL=https://pub.dev dart pub get，再运行 dart analyze。
2. 在包目录运行 dart --disable-dart-dev --packages=.dart_tool/package_config.json hook/build.dart --check-manifest。此命令只检查 SOURCES_UPSTREAM.json 的字段、重复项及其与 SOURCES_SHA256SUMS 的一致性。
3. 可选离线预填。将 SUPERXD_MANGA_NATIVE_CACHE_DIR 设为包含清单中全部原名 tar.gz 的目录并导出。构建钩子优先只读复用它。若 hooks_runner 过滤了环境变量，先在包目录执行 dart --disable-dart-dev --packages=.dart_tool/package_config.json hook/build.dart --prepare-cache ../../.dart_tool/hooks_runner/shared/superxd_manga_native/downloads。该命令逐包校验和复制，缺包或哈希错误立即失败。
4. 回仓库根目录运行 PUB_HOSTED_URL=https://pub.dev flutter pub get 和 PUB_HOSTED_URL=https://pub.dev flutter test test/manga_native_test.dart test/manga_archive_filters_test.dart。首次构建会从固定 HTTPS 地址补齐缺少的源码包。预填只覆盖本引擎，其他依赖仍按各自流程准备。

- 下载缓存位于根目录 .dart_tool/hooks_runner/shared/superxd_manga_native/downloads。构建钩子校验 SHA-256 后解压到临时目录，按清单摘要发布共享源码树。清单变动会重新准备，清理工作树的 .dart_tool 会丢弃此缓存。
- 各目标独立生成头文件与库。先构建 libjpeg-turbo 的 jpeg-static，将 JPEG_BUILD_DIR、JPEG_LIB_PATH 与 SXD_SOURCES_DIR 交给主 CMake，只打包 superxd_manga_native 动态库。
- Linux、Android、macOS 与 iOS 真机和模拟器使用 native_toolchain_cmake。鸿蒙使用 SDK 的 ohos.toolchain.cmake，剥离外层 CCC_OVERRIDE_OPTIONS。上游构建选项以 src/CMakeLists.txt 和 hook/build.dart 为准。

# 接口与预算

- 入口为 package:superxd_manga_native/superxd_manga_native.dart。MangaNativeBridge 同步调用 C ABI，耗时操作交给 MangaNativeWorker.run，每个任务使用独立取消标志。cancel 发出协作取消请求，仍须等待任务退出才能释放输入和临时文件。
- listFile 返回源归档的原始索引，目录被略过，提取时使用条目的 index。支持 ZIP、TAR、RAR、RAR5、7Z。加密、路径穿越、链接和设备条目拒收。extractEntryToFile 与 writeCbz 只新建宿主指定的目标，CBZ 采用 ZIP Store。
- MangaArchiveLimits 限制条目数、名称的 UTF-8 字节数、单项与总解压量。maxExtractBytes 可额外收紧目标页上限。应用侧从授权句柄读取归档，提供只读 PageLease。页面和脚本不接触路径或原生指针。
- probeMemory 和 probeFile 按内容识别图像。decodeTileMemory 与 decodeTileFile 按原图坐标取矩形，sampleSize 可取 1、2、4、8。输出宽高按采样倍数向上取整，像素为 RGBA8888，premultiplyAlpha 控制预乘。展示层按 exifOrientation 旋转或镜像。
- 顺序 JPEG 和非交错 PNG 逐行解码。WebP 和 JPEG 2000（JP2、J2K）使用区域解码。多扫描 JPEG、交错 PNG、AVIF 和 JPEG XL 先核对整图预算。APNG 返回默认图，其他动图只取首帧。
- JPEG 解码限 8 位。JPEG 2000 支持 1 至 4 个通道、8 至 16 位深度，源瓦片最多 4096 个。文件探测和解码使用只读 mmap，宿主须确保普通文件在调用期间不可变。
- MangaTileRequest 的 maxOutputBytes 限制瓦片字节数，maxWorkingBytes 限制桥接层临时像素缓冲及整图展开预算。压缩输入、库内部状态、Dart 返回副本和并发任务也会占用内存。应分别限制输入与并发，不能将单次预算当作进程内存上限。
- JPEG XL 内存管理器另行限制解码器托管的分配量，探测上限为 1 MiB，解码取 1 MiB 与 maxWorkingBytes 中的较大值。整图 RGBA 缓冲仍须满足 maxWorkingBytes。
- C 端所有权见 src/sxd_manga_native.h。Dart 封装复制列表与像素后释放原生资源。失败通过 MangaNativeException.status 上报，不带原始路径或第三方诊断文本。

# 声明式分块

- 解码文件和内存时可传 MangaNativeDescrambleSpec。应用侧的 MangaImageDescrambleSpec 负责解析 pages 或 getPageList 返回的页面对象，url 或 uri 二选一，可选 descramble。原始字符串页面仍有效。
- grid 使用 rows 与 cols，fixedTile 使用 tileWidth 与 tileHeight，stripHorizontal 和 stripVertical 使用 slices。完整块数为 1 到 4096。keepTrailing 保留右边和底边的零散像素，includeInLast 把余量并入最后一行或列，随块移动。源块按行或列无法无损铺满时拒绝。
- order 必须是从零开始的完整置换。mapping 默认 destToSrc，目标序号查源序号。srcToDest 则按源序号查目标序号。transform 可以取统一值或按目标序号逐块指定 none、flipH、flipV、rot90、rot180、rot270。
- 也可用 seedShuffle 代替 order，指定 algorithm 和 seed。维度可在 seedShuffle 里按 rows、cols 或 sliceCount 给出。整数种子取低 32 位，字符串种子取 UTF-8 的 MD5 前四字节小端值。md5Strip 一律按字符串归一化后使用 lcg32。离线只保存归一化种子。
- lcg32、xorshift32 与 mulberry32 的无符号 32 位序列见 sxd_manga_descramble.c。使用降序 Fisher–Yates，每步以 next 对剩余项数取余。固定向量和像素对照见 manga_native_test.dart。
- 样点以目标瓦片原点为准。布局表、命中的块和临时区域计入 maxWorkingBytes。顺序 PNG 和 JPEG 在一次扫描中收集目标样点，WebP 和 JPEG 2000 仅合批有界区域，其它整帧格式仍须满足原有预算。

# 来源、许可与升级

1. 逐个核实官方发布版本或完整提交、归档下载地址和 SHA-256，更新 SOURCES_UPSTREAM.json 与同顺序的 SOURCES_SHA256SUMS。后者每行是小写哈希、两个空格和文件名。在源码包目录运行 sha256sum -c 指向该清单可复验实物。源码包及解压目录留在构建缓存。
2. 审阅实际链接组件的许可、版权、变动和传递依赖，更新仓库 assets/third_party_notices.txt 第二节与第七节。RAR 由 libarchive 读取，禁止引入非自由 UnRAR 与 GPL-2.0-only 代码。XZ 只取 liblzma，Zstandard 选用 BSD 许可。
3. 核对 C ABI 布局、格式位和 Dart 声明。运行包分析、清单校验、漫画原生测试、许可页和全局规范测试。升级解码器时用真实样本检查尺寸、像素、拒绝超限和取消清理。
4. 逐架构核实 Android、鸿蒙与 iOS 构建。iOS 模拟器通过 tool/ios_engine_smoke.dart 校验 ABI、格式位和 PNG 探测。用相同构建条件比较升级前后 APK、HAP 和 iOS 包体，预算见 tool/apk_size_check.dart 和 tool/ohos/check_hap.py。
