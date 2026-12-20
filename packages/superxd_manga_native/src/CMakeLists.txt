cmake_minimum_required(VERSION 3.20)
project(superxd_manga_native LANGUAGES C CXX)

if(NOT IS_DIRECTORY "${SXD_SOURCES_DIR}" OR NOT IS_DIRECTORY "${JPEG_BUILD_DIR}"
    OR NOT EXISTS "${JPEG_LIB_PATH}")
  message(FATAL_ERROR "Run hook/build.dart to prepare sources and jpeg-static first")
endif()
set(deps "${SXD_SOURCES_DIR}")
set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN YES)
if(NOT MSVC)
  add_compile_options(
    -Os
    -ffunction-sections
    -fdata-sections
    -fno-unwind-tables
    -fno-asynchronous-unwind-tables
  )
endif()
find_package(Threads REQUIRED)

function(disable_options)
  foreach(name IN LISTS ARGN)
    set(${name} OFF CACHE BOOL "" FORCE)
  endforeach()
endfunction()
disable_options(BUILD_SHARED_LIBS BUILD_TESTING)
# 避免子工程探测到宿主的图像库，尤其是在交叉编译时。
foreach(name PNG JPEG TIFF GIF OpenEXR)
  set(CMAKE_DISABLE_FIND_PACKAGE_${name} TRUE)
endforeach()

# libarchive 通过 find_package 查库。预置本次构建目标和已锁定版本的符号，
# 免得 try_compile 在静态库尚未生成时探测失败并回退外部程序。
disable_options(ZLIB_BUILD_SHARED ZLIB_BUILD_MINIZIP ZLIB_BUILD_TESTING ZLIB_INSTALL)
set(ZLIB_BUILD_STATIC ON CACHE BOOL "" FORCE)
add_subdirectory("${deps}/zlib" zlib EXCLUDE_FROM_ALL)
if(NOT TARGET ZLIB::ZLIB)
  add_library(ZLIB::ZLIB ALIAS zlibstatic)
endif()
set(ZLIB_LIBRARY ZLIB::ZLIBSTATIC)
set(ZLIB_INCLUDE_DIR "${deps}/zlib")

set(BZIP2_INCLUDE_DIR "${deps}/bzip2")
set(BZIP2_LIBRARIES sxd_bz2)
set(BZIP2_NEED_PREFIX ON)
set(bz2_sources blocksort.c huffman.c crctable.c randtable.c compress.c decompress.c bzlib.c)
list(TRANSFORM bz2_sources PREPEND "${BZIP2_INCLUDE_DIR}/")
add_library(sxd_bz2 STATIC ${bz2_sources})

disable_options(XZ_NLS XZ_DOC XZ_TOOL_XZ XZ_TOOL_XZDEC XZ_TOOL_LZMADEC
                XZ_TOOL_LZMAINFO XZ_TOOL_SCRIPTS)
add_subdirectory("${deps}/xz" xz EXCLUDE_FROM_ALL)
set(LIBLZMA_INCLUDE_DIR "${deps}/xz/src/liblzma/api")
set(LIBLZMA_LIBRARY liblzma)
set(LIBLZMA_HAS_AUTO_DECODER ON)
set(LIBLZMA_HAS_EASY_ENCODER ON)
set(LIBLZMA_HAS_LZMA_PRESET ON)

set(LZ4_INCLUDE_DIR "${deps}/lz4/lib")
set(LZ4_LIBRARY sxd_lz4)
add_library(sxd_lz4 STATIC "${LZ4_INCLUDE_DIR}/lz4.c" "${LZ4_INCLUDE_DIR}/lz4hc.c"
            "${LZ4_INCLUDE_DIR}/lz4frame.c" "${LZ4_INCLUDE_DIR}/xxhash.c")
set(ZSTD_INCLUDE_DIR "${deps}/zstd/lib")
set(ZSTD_LIBRARY sxd_zstd)
file(GLOB zstd_sources "${ZSTD_INCLUDE_DIR}/common/*.c" "${ZSTD_INCLUDE_DIR}/decompress/*.c")
add_library(sxd_zstd STATIC ${zstd_sources})
target_compile_definitions(sxd_zstd PRIVATE ZSTD_DISABLE_ASM)
set(HAVE_LIBZSTD ON)
set(HAVE_ZSTD_compressStream OFF)
set(HAVE_ZSTD_minCLevel OFF)

disable_options(ENABLE_TEST ENABLE_TAR ENABLE_CPIO ENABLE_CAT ENABLE_UNZIP
                ENABLE_OPENSSL ENABLE_LIBXML2 ENABLE_BSDXML ENABLE_EXPAT ENABLE_ICONV
                ENABLE_CNG ENABLE_ACL ENABLE_XATTR ENABLE_LZO ENABLE_LIBB2 ENABLE_MD
                ENABLE_PCREPOSIX ENABLE_PCRE2POSIX ENABLE_MBEDTLS ENABLE_NETTLE
                ENABLE_WERROR ENABLE_INSTALL)
foreach(backend ZLIB BZip2 LZMA LZ4 ZSTD)
  set(ENABLE_${backend} ON CACHE BOOL "" FORCE)
endforeach()
# 压缩过滤器只走内置库，禁用 libarchive 的外部进程路径和 iOS 禁用的 API。
set(HAVE_FORK OFF)
set(HAVE_VFORK OFF)
set(HAVE_POSIX_SPAWNP OFF)
add_subdirectory("${deps}/libarchive" libarchive EXCLUDE_FROM_ALL)
if(ANDROID)
  target_include_directories(archive_static PRIVATE "${deps}/libarchive/contrib/android/include")
endif()

# libjpeg-turbo 必须作为单独的 CMake 工程生成 jconfig.h 与 libjpeg.a。
add_library(sxd_jpeg STATIC IMPORTED)
set_target_properties(sxd_jpeg PROPERTIES IMPORTED_LOCATION "${JPEG_LIB_PATH}"
    INTERFACE_INCLUDE_DIRECTORIES "${JPEG_BUILD_DIR};${deps}/libjpeg-turbo/src")

# 只编译 PNG 读路径，避开鸿蒙交叉预处理生成配置头时的 sysroot 问题。
set(png_sources png.c pngerror.c pngget.c pngmem.c pngpread.c pngread.c
                pngrio.c pngrtran.c pngrutil.c pngset.c pngtrans.c)
list(TRANSFORM png_sources PREPEND "${deps}/libpng/")
configure_file("${deps}/libpng/scripts/pnglibconf.h.prebuilt" png/pnglibconf.h COPYONLY)
add_library(sxd_png STATIC ${png_sources})
target_compile_definitions(sxd_png PRIVATE PNG_ARM_NEON_OPT=0)
target_include_directories(sxd_png PUBLIC "${deps}/libpng" "${CMAKE_CURRENT_BINARY_DIR}/png")
target_link_libraries(sxd_png PRIVATE ZLIB::ZLIB)

disable_options(WEBP_BUILD_ANIM_UTILS WEBP_BUILD_CWEBP WEBP_BUILD_DWEBP
                WEBP_BUILD_GIF2WEBP WEBP_BUILD_IMG2WEBP WEBP_BUILD_VWEBP
                WEBP_BUILD_WEBPINFO WEBP_BUILD_LIBWEBPMUX WEBP_BUILD_WEBPMUX
                WEBP_BUILD_EXTRAS WEBP_USE_THREAD)
add_subdirectory("${deps}/libwebp" libwebp EXCLUDE_FROM_ALL)
# 上游 webpdemux 会连上完整编码器，这里只取首帧所需的 demux。
add_library(sxd_webpdemux STATIC "${deps}/libwebp/src/demux/demux.c")
target_include_directories(sxd_webpdemux PUBLIC "${deps}/libwebp/src"
                           PRIVATE "${deps}/libwebp")
target_link_libraries(sxd_webpdemux PRIVATE webpdecoder)

disable_options(BUILD_CODEC BUILD_JPIP BUILD_DOC BUILD_UNIT_TESTS OPJ_USE_THREAD)
add_subdirectory("${deps}/openjpeg" openjpeg EXCLUDE_FROM_ALL)

# dav1d 无需 Meson 或汇编器。按上游 src/meson.build 将模板分别实例化。
set(dav "${deps}/dav1d")
set(dav_config "${CMAKE_CURRENT_BINARY_DIR}/dav1d")
file(CONFIGURE OUTPUT "${dav_config}/config.h" CONTENT [=[
#define HAVE_ASM 0
#define CONFIG_8BPC 1
#define CONFIG_16BPC 1
#define TRIM_DSP_FUNCTIONS 1
#define CONFIG_LOG 0
#define HAVE_PTHREAD_SETNAME_NP 0
#define HAVE_POSIX_MEMALIGN 1
#define HAVE_CLOCK_GETTIME 1
#define HAVE_C11_GENERIC 1
#define HAVE_UNISTD_H 1
#define HAVE_SYS_TYPES_H 1
#define ENDIANNESS_BIG 0
]=])
file(STRINGS "${dav}/meson.build" dav_version REGEX "version *: *'[0-9]+[.][0-9]+[.][0-9]+'")
string(REGEX MATCH "[0-9]+[.][0-9]+[.][0-9]+" VCS_TAG "${dav_version}")
configure_file("${dav}/include/vcs_version.h.in" dav1d/vcs_version.h @ONLY)
file(GLOB dav_sources "${dav}/src/*.c")
file(GLOB dav_templates "${dav}/src/*_tmpl.c")
list(REMOVE_ITEM dav_sources ${dav_templates})
add_library(sxd_dav1d STATIC ${dav_sources})
target_include_directories(sxd_dav1d PUBLIC "${dav}/include" PRIVATE "${dav}" "${dav_config}")
target_link_libraries(sxd_dav1d PRIVATE Threads::Threads)
foreach(depth 8 16)
  add_library(dav1d_${depth} OBJECT ${dav_templates})
  target_compile_definitions(dav1d_${depth} PRIVATE BITDEPTH=${depth})
  target_include_directories(dav1d_${depth} PRIVATE "${dav}/include" "${dav}" "${dav_config}")
  target_sources(sxd_dav1d PRIVATE $<TARGET_OBJECTS:dav1d_${depth}>)
endforeach()

set(avif "${deps}/libavif")
set(yuv "${avif}/third_party/libyuv")
file(GLOB avif_sources "${avif}/src/*.c")
list(FILTER avif_sources EXCLUDE REGEX "/(codec_(aom|gav1|rav1e|svt|avm|libgav1)|write|reformat_libsharpyuv)[.]c$")
set(yuv_sources planar_functions.c row_common.c scale.c scale_common.c scale_any.c)
list(TRANSFORM yuv_sources PREPEND "${yuv}/source/")
add_library(sxd_avif STATIC ${avif_sources} ${yuv_sources})
target_compile_definitions(sxd_avif PRIVATE AVIF_CODEC_DAV1D=1)
target_include_directories(sxd_avif PUBLIC "${avif}/include" PRIVATE "${yuv}/include")
target_link_libraries(sxd_avif PRIVATE sxd_dav1d)

foreach(feature TOOLS MANPAGES BENCHMARK EXAMPLES JNI SJPEG OPENEXR DOXYGEN TCMALLOC
                TRANSCODE_JPEG PLUGINS VIEWERS DEVTOOLS FUZZERS)
  disable_options(JPEGXL_ENABLE_${feature})
endforeach()
set(JPEGXL_ENABLE_SKCMS ON CACHE BOOL "" FORCE)
set(JPEGXL_BUNDLE_SKCMS ON CACHE BOOL "" FORCE)
set(JPEGXL_STATIC ON CACHE BOOL "" FORCE)
if(APPLE)
  set(LINKER_SUPPORT_EXCLUDE_LIBS OFF)
endif()
# 仅生成目标 ABI 的基础 SIMD 指令集，避免每种扩展都生成一份解码器。
add_compile_definitions(HWY_COMPILE_ONLY_STATIC)
add_subdirectory("${deps}/libjxl" libjxl EXCLUDE_FROM_ALL)

add_library(superxd_manga_native SHARED sxd_manga_archive.c sxd_manga_image.c sxd_manga_descramble.c)
set_target_properties(superxd_manga_native PROPERTIES
    C_VISIBILITY_PRESET hidden CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN YES
    LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}" RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}")
target_include_directories(superxd_manga_native PRIVATE
    "${deps}/openjpeg/src/lib/openjp2" "${CMAKE_CURRENT_BINARY_DIR}/openjpeg/src/lib/openjp2")
target_link_libraries(superxd_manga_native PRIVATE archive_static ZLIB::ZLIB sxd_jpeg sxd_png
                      sxd_webpdemux openjp2 sxd_avif jxl_dec m)
if(APPLE)
  # 部分静态依赖显式声明了默认可见性。由 ABI 头生成 Mach-O 导出表，避免带出这些符号。
  set(header "${CMAKE_CURRENT_SOURCE_DIR}/sxd_manga_native.h")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${header}")
  file(STRINGS "${header}" exports REGEX "^SXD_MANGA_EXPORT ")
  list(TRANSFORM exports REPLACE ".* (sxd_manga_[a-z0-9_]+)[(].*" "_\\1")
  list(JOIN exports "\n" symbols)
  set(export_file "${CMAKE_CURRENT_BINARY_DIR}/sxd_manga.exports")
  file(WRITE "${export_file}" "${symbols}\n")
  target_link_options(superxd_manga_native PRIVATE -Wl,-dead_strip
                      "LINKER:-exported_symbols_list,${export_file}")
else()
  target_link_options(superxd_manga_native PRIVATE -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,--no-undefined)
  if(ANDROID)
    target_link_options(superxd_manga_native PRIVATE -Wl,-z,max-page-size=16384)
  endif()
endif()
