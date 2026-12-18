#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#ifndef _FILE_OFFSET_BITS
#define _FILE_OFFSET_BITS 64
#endif

#include "sxd_manga_native.h"

#include <archive.h>
#include <archive_entry.h>
#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif

enum { CHUNK_SIZE = 64 * 1024 };

uint32_t sxd_manga_abi_version(void) { return 1; }

uint32_t sxd_manga_supported_formats(void) {
  return SXD_FORMAT_ZIP | SXD_FORMAT_TAR | SXD_FORMAT_RAR | SXD_FORMAT_RAR5 |
         SXD_FORMAT_7Z | SXD_FORMAT_JPEG | SXD_FORMAT_PNG | SXD_FORMAT_WEBP |
         SXD_FORMAT_JP2 | SXD_FORMAT_AVIF | SXD_FORMAT_JXL;
}

void sxd_manga_free(void *ptr) { free(ptr); }

void sxd_manga_cancel(int32_t *flag) {
  if (flag) __atomic_store_n(flag, 1, __ATOMIC_RELAXED);
}

bool sxd_manga_is_cancelled(const int32_t *flag) {
  return sxd_manga_cancelled(flag);
}

// 不将 libarchive 可能包含私有路径及文件名的错误文本带出边界。
static int32_t result(SxdStatus status, char *err, size_t cap) {
  static const char *const messages[] = {
      [SXD_STATUS_OK] = "",
      [SXD_STATUS_INVALID_ARGUMENT] = "Invalid archive argument",
      [SXD_STATUS_IO] = "Archive I/O failed",
      [SXD_STATUS_UNSUPPORTED] = "Archive format unavailable",
      [SXD_STATUS_CORRUPT] = "Invalid or damaged archive",
      [SXD_STATUS_LIMIT_EXCEEDED] = "Archive limit exceeded",
      [SXD_STATUS_CANCELLED] = "Archive operation cancelled",
      [SXD_STATUS_UNSAFE_PATH] = "Unsafe archive entry",
      [SXD_STATUS_ENCRYPTED_ARCHIVE] = "Encrypted archive",
      [SXD_STATUS_NOT_FOUND] = "Entry not found",
      [SXD_STATUS_OUT_OF_MEMORY] = "Archive allocation failed",
  };
  if (err && cap) snprintf(err, cap, "%s", messages[status]);
  return (int32_t)status;
}

// libarchive 依赖 LC_CTYPE 转换 7z 的 UTF-16 名称。只影响当前原生调用线程。
static locale_t utf8_locale(void) {
#ifdef __APPLE__
  return newlocale(LC_CTYPE_MASK, "en_US.UTF-8", (locale_t)0);
#else
  return newlocale(LC_CTYPE_MASK, "C.UTF-8", (locale_t)0);
#endif
}

// 名称只供显示和写入 CBZ。文件系统目的地始终由调用方单独提供。
static SxdStatus check_name(const char *name, uint32_t max_bytes, bool directory) {
  if (!name || !*name || name[0] == '/') return SXD_STATUS_UNSAFE_PATH;
  const char *part = name;
  for (const char *p = name;; ++p) {
    if ((size_t)(p - name) > max_bytes) return SXD_STATUS_LIMIT_EXCEEDED;
    if (*p == '/' || *p == '\0') {
      if (p - part == 2 && part[0] == '.' && part[1] == '.') {
        return SXD_STATUS_UNSAFE_PATH;
      }
      if (!*p) {
        if (!directory && (part == p || (p - part == 1 && *part == '.'))) {
          return SXD_STATUS_UNSAFE_PATH;
        }
        return SXD_STATUS_OK;
      }
      part = p + 1;
    } else if (*p == '\\' || *p == ':' || (unsigned char)*p < 32) {
      return SXD_STATUS_UNSAFE_PATH;
    }
  }
}

static bool enable_readers(struct archive *a) {
  // ARCHIVE_WARN 可能表示回退到外部解压进程，只接受内置解码器。
  return archive_read_support_format_zip(a) == ARCHIVE_OK &&
         archive_read_support_format_tar(a) == ARCHIVE_OK &&
         archive_read_support_format_7zip(a) == ARCHIVE_OK &&
         archive_read_support_format_rar(a) == ARCHIVE_OK &&
         archive_read_support_format_rar5(a) == ARCHIVE_OK &&
         archive_read_support_filter_gzip(a) == ARCHIVE_OK &&
         archive_read_support_filter_bzip2(a) == ARCHIVE_OK &&
         archive_read_support_filter_xz(a) == ARCHIVE_OK &&
         archive_read_support_filter_lzma(a) == ARCHIVE_OK &&
         archive_read_support_filter_lz4(a) == ARCHIVE_OK &&
         archive_read_support_filter_zstd(a) == ARCHIVE_OK;
}

void sxd_manga_archive_list_free(SxdArchiveList *list) {
  if (!list) return;
  for (uint32_t i = 0; i < list->count; ++i) free(list->entries[i].name);
  free(list->entries);
  *list = (SxdArchiveList){0};
}

static SxdStatus append_entry(SxdArchiveList *list, size_t *capacity,
                              const char *name, uint64_t size, uint32_t index) {
  if (list->count == *capacity) {
    size_t next = *capacity ? *capacity * 2 : 16;
    if (next > SIZE_MAX / sizeof(SxdArchiveEntry)) return SXD_STATUS_LIMIT_EXCEEDED;
    void *items = realloc(list->entries, next * sizeof(SxdArchiveEntry));
    if (!items) return SXD_STATUS_OUT_OF_MEMORY;
    list->entries = items;
    *capacity = next;
  }
  char *copy = strdup(name);
  if (!copy) return SXD_STATUS_OUT_OF_MEMORY;
  list->entries[list->count++] = (SxdArchiveEntry){copy, size, index};
  return SXD_STATUS_OK;
}

typedef struct {
  uint32_t index;
  int fd;
  uint8_t *data;
  uint64_t written;
  bool found;
} Extraction;

static SxdStatus write_chunk(int fd, const uint8_t *data, size_t size) {
  while (size) {
    ssize_t n = write(fd, data, size);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) return SXD_STATUS_IO;
    data += n;
    size -= (size_t)n;
  }
  return SXD_STATUS_OK;
}

// 未声明大小的条目即使只列目录也要分块计数，确保总量限制有效。
static SxdStatus stream_entry(struct archive *a, Extraction *target,
                              const int32_t *cancel_flag, uint64_t budget,
                              uint64_t *bytes) {
  uint8_t buffer[CHUNK_SIZE];
  size_t capacity = 0;
  *bytes = 0;
  for (;;) {
    if (sxd_manga_cancelled(cancel_flag)) return SXD_STATUS_CANCELLED;
    la_ssize_t n = archive_read_data(a, buffer, sizeof(buffer));
    if (n < 0) return SXD_STATUS_CORRUPT;
    if (!n) return SXD_STATUS_OK;
    if ((uint64_t)n > budget - *bytes) return SXD_STATUS_LIMIT_EXCEEDED;
    if (target && target->fd >= 0) {
      SxdStatus status = write_chunk(target->fd, buffer, (size_t)n);
      if (status != SXD_STATUS_OK) return status;
    } else if (target) {
      uint64_t required = *bytes + (uint64_t)n;
      if (required > SIZE_MAX) return SXD_STATUS_LIMIT_EXCEEDED;
      if (required > capacity) {
        size_t next = capacity <= SIZE_MAX / 2 ? capacity * 2 : SIZE_MAX;
        if (next < required) next = (size_t)required;
        if (next > budget) next = (size_t)budget;
        void *data = realloc(target->data, next);
        if (!data) return SXD_STATUS_OUT_OF_MEMORY;
        target->data = data;
        capacity = next;
      }
      memcpy(target->data + (size_t)*bytes, buffer, (size_t)n);
    }
    *bytes += (uint64_t)n;
  }
}

static SxdStatus scan(struct archive *a, const SxdArchiveLimits *limits,
                      const int32_t *cancel_flag, SxdArchiveList *list,
                      Extraction *target) {
  size_t capacity = 0;
  uint64_t remaining = limits->max_total_uncompressed_bytes;
  // 外层压缩的 TAR 无法 seek 跳过数据。分块消耗，避免在一次 skip 内长时间无法取消。
  bool filtered = archive_filter_code(a, 0) != ARCHIVE_FILTER_NONE;
  for (uint32_t index = 0;; ++index) {
    if (sxd_manga_cancelled(cancel_flag)) return SXD_STATUS_CANCELLED;
    struct archive_entry *entry = NULL;
    int rc = archive_read_next_header(a, &entry);
    if (archive_read_has_encrypted_entries(a) > 0 ||
        (entry && archive_entry_is_encrypted(entry))) {
      return SXD_STATUS_ENCRYPTED_ARCHIVE;
    }
    if (rc == ARCHIVE_EOF) break;
    if (rc != ARCHIVE_OK || !entry) return SXD_STATUS_CORRUPT;
    if (index >= limits->max_entries) return SXD_STATUS_LIMIT_EXCEEDED;
    bool directory = archive_entry_filetype(entry) == AE_IFDIR;
    if ((!directory && archive_entry_filetype(entry) != AE_IFREG) ||
        archive_entry_hardlink_is_set(entry) || archive_entry_symlink(entry)) {
      return SXD_STATUS_UNSAFE_PATH;
    }
    const char *name = archive_entry_pathname_utf8(entry);
    SxdStatus status = check_name(name, limits->max_entry_name_bytes, directory);
    if (status != SXD_STATUS_OK) return status;

    // 全包逐项复核硬上限，仅目标页额外受本次请求的单页预算约束。
    bool selected = target && index == target->index && !directory;
    uint64_t budget = remaining;
    if (budget > limits->max_entry_bytes) budget = limits->max_entry_bytes;
    if (selected && limits->max_extract_bytes && budget > limits->max_extract_bytes) {
      budget = limits->max_extract_bytes;
    }
    bool known = archive_entry_size_is_set(entry);
    if (known && archive_entry_size(entry) < 0) return SXD_STATUS_CORRUPT;
    uint64_t size = known ? (uint64_t)archive_entry_size(entry) : 0;
    if (size > budget) return SXD_STATUS_LIMIT_EXCEEDED;
    if (list && !directory) {
      status = append_entry(list, &capacity, name, size, index);
      if (status != SXD_STATUS_OK) return status;
    }
    if (selected || !known ||
        (filtered && (archive_format(a) & ARCHIVE_FORMAT_BASE_MASK) == ARCHIVE_FORMAT_TAR)) {
      uint64_t actual;
      status = stream_entry(a, selected ? target : NULL, cancel_flag,
                            known ? size : budget, &actual);
      if (status != SXD_STATUS_OK) return status;
      if (known && actual != size) return SXD_STATUS_CORRUPT;
      size = actual;
      if (selected) {
        target->written = size;
        target->found = true;
      }
      if (list && !directory) list->entries[list->count - 1].size = size;
    } else if (archive_read_data_skip(a) != ARCHIVE_OK) {
      return SXD_STATUS_CORRUPT;
    }
    remaining -= size;
  }
  return target && !target->found ? SXD_STATUS_NOT_FOUND : SXD_STATUS_OK;
}

static SxdStatus read_archive(const char *path, const SxdArchiveLimits *limits,
                              const int32_t *cancel_flag, SxdArchiveList *list,
                              Extraction *target) {
  if (!path || !*path || !limits) return SXD_STATUS_INVALID_ARGUMENT;
  if (!cancel_flag) cancel_flag = limits->cancel_flag;
  if (sxd_manga_cancelled(cancel_flag)) return SXD_STATUS_CANCELLED;
  int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
  if (fd < 0) return SXD_STATUS_IO;
  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
    close(fd);
    return SXD_STATUS_IO;
  }

  locale_t locale = utf8_locale();
  locale_t previous = locale ? uselocale(locale) : (locale_t)0;
  struct archive *a = archive_read_new();
  SxdStatus status;
  if (!a) {
    status = SXD_STATUS_OUT_OF_MEMORY;
  } else if (!enable_readers(a)) {
    status = SXD_STATUS_UNSUPPORTED;
  } else if (archive_read_open_fd(a, fd, CHUNK_SIZE) != ARCHIVE_OK) {
    status = SXD_STATUS_CORRUPT;
  } else {
    status = scan(a, limits, cancel_flag, list, target);
    if (archive_read_has_encrypted_entries(a) > 0) status = SXD_STATUS_ENCRYPTED_ARCHIVE;
  }
  if (a && archive_read_free(a) != ARCHIVE_OK && status == SXD_STATUS_OK) {
    status = SXD_STATUS_IO;
  }
  if (previous) uselocale(previous);
  if (locale) freelocale(locale);
  close(fd);
  return sxd_manga_cancelled(cancel_flag) ? SXD_STATUS_CANCELLED : status;
}

int32_t sxd_manga_archive_list_file(const char *path, const SxdArchiveLimits *limits,
                                    SxdArchiveList *out_list, char *err, size_t cap) {
  if (!out_list) return result(SXD_STATUS_INVALID_ARGUMENT, err, cap);
  *out_list = (SxdArchiveList){0};
  SxdStatus status = read_archive(path, limits, NULL, out_list, NULL);
  if (status != SXD_STATUS_OK) sxd_manga_archive_list_free(out_list);
  return result(status, err, cap);
}

int32_t sxd_manga_archive_extract_entry_to_memory(
    const char *path, uint32_t index, const SxdArchiveLimits *limits,
    const int32_t *cancel_flag, uint8_t **out_data, size_t *out_len,
    char *err, size_t cap) {
  if (out_data) *out_data = NULL;
  if (out_len) *out_len = 0;
  if (!out_data || !out_len) return result(SXD_STATUS_INVALID_ARGUMENT, err, cap);
  Extraction target = {.index = index, .fd = -1};
  SxdStatus status = read_archive(path, limits, cancel_flag, NULL, &target);
  if (status == SXD_STATUS_OK) {
    *out_data = target.data;
    *out_len = (size_t)target.written;
  } else {
    free(target.data);
  }
  return result(status, err, cap);
}

static int create_file(const char *path) {
  return open(path, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC, 0600);
}

static SxdStatus finish_file(int fd, const char *path, const int32_t *cancel_flag,
                             SxdStatus status) {
  if (close(fd) != 0) status = SXD_STATUS_IO;
  if (status == SXD_STATUS_OK && sxd_manga_cancelled(cancel_flag)) {
    status = SXD_STATUS_CANCELLED;
  }
  if (status != SXD_STATUS_OK && unlink(path) != 0 && errno != ENOENT) {
    return SXD_STATUS_IO;
  }
  return status;
}

int32_t sxd_manga_archive_extract_entry_to_file(
    const char *path, uint32_t index, const char *dest_path,
    const SxdArchiveLimits *limits, const int32_t *cancel_flag,
    uint64_t *out_written, char *err, size_t cap) {
  if (out_written) *out_written = 0;
  if (!out_written || !dest_path || !*dest_path || !limits || !path || !*path) {
    return result(SXD_STATUS_INVALID_ARGUMENT, err, cap);
  }
  if (!cancel_flag) cancel_flag = limits->cancel_flag;
  if (sxd_manga_cancelled(cancel_flag)) return result(SXD_STATUS_CANCELLED, err, cap);
  Extraction target = {.index = index, .fd = create_file(dest_path)};
  if (target.fd < 0) return result(SXD_STATUS_IO, err, cap);
  SxdStatus status = read_archive(path, limits, cancel_flag, NULL, &target);
  if (status == SXD_STATUS_OK && fchmod(target.fd, 0400) != 0) status = SXD_STATUS_IO;
  status = finish_file(target.fd, dest_path, cancel_flag, status);
  if (status == SXD_STATUS_OK) *out_written = target.written;
  return result(status, err, cap);
}

static SxdStatus write_page(struct archive *a, const SxdCbzEntry *page,
                            const int32_t *cancel_flag) {
  SxdStatus status = check_name(page->name, UINT16_MAX, false);
  if (status != SXD_STATUS_OK) return status;
  if (page->length > (size_t)INT64_MAX) return SXD_STATUS_LIMIT_EXCEEDED;
  if (!page->data && page->length) return SXD_STATUS_INVALID_ARGUMENT;
  struct archive_entry *entry = archive_entry_new();
  if (!entry) return SXD_STATUS_OUT_OF_MEMORY;
  archive_entry_set_pathname(entry, page->name);
  archive_entry_set_filetype(entry, AE_IFREG);
  archive_entry_set_perm(entry, 0644);
  archive_entry_set_size(entry, (int64_t)page->length);
  int rc = archive_write_header(a, entry);
  archive_entry_free(entry);
  if (rc != ARCHIVE_OK) return SXD_STATUS_IO;
  for (size_t offset = 0; offset < page->length;) {
    if (sxd_manga_cancelled(cancel_flag)) return SXD_STATUS_CANCELLED;
    size_t size = page->length - offset;
    if (size > CHUNK_SIZE) size = CHUNK_SIZE;
    la_ssize_t written = archive_write_data(a, page->data + offset, size);
    if (written <= 0) return SXD_STATUS_IO;
    offset += (size_t)written;
  }
  return archive_write_finish_entry(a) == ARCHIVE_OK ? SXD_STATUS_OK : SXD_STATUS_IO;
}

int32_t sxd_manga_archive_write_cbz(const char *dest_path, const SxdCbzEntry *entries,
                                    uint32_t count, const int32_t *cancel_flag,
                                    char *err, size_t cap) {
  if (!dest_path || !*dest_path || !entries || !count) {
    return result(SXD_STATUS_INVALID_ARGUMENT, err, cap);
  }
  if (sxd_manga_cancelled(cancel_flag)) return result(SXD_STATUS_CANCELLED, err, cap);
  int fd = create_file(dest_path);
  if (fd < 0) return result(SXD_STATUS_IO, err, cap);
  locale_t locale = utf8_locale();
  locale_t previous = locale ? uselocale(locale) : (locale_t)0;
  struct archive *a = archive_write_new();
  SxdStatus status = SXD_STATUS_OK;
  if (!a) {
    status = SXD_STATUS_OUT_OF_MEMORY;
  } else if (archive_write_set_format_zip(a) != ARCHIVE_OK ||
             archive_write_zip_set_compression_store(a) != ARCHIVE_OK ||
             archive_write_open_fd(a, fd) != ARCHIVE_OK) {
    status = SXD_STATUS_IO;
  } else {
    for (uint32_t i = 0; i < count; ++i) {
      if (sxd_manga_cancelled(cancel_flag)) {
        status = SXD_STATUS_CANCELLED;
        break;
      }
      status = write_page(a, &entries[i], cancel_flag);
      if (status != SXD_STATUS_OK) break;
    }
    if (status == SXD_STATUS_OK && archive_write_close(a) != ARCHIVE_OK) {
      status = SXD_STATUS_IO;
    }
  }
  if (a) {
    if (status != SXD_STATUS_OK) archive_write_fail(a);
    if (archive_write_free(a) != ARCHIVE_OK && status == SXD_STATUS_OK) {
      status = SXD_STATUS_IO;
    }
  }
  if (previous) uselocale(previous);
  if (locale) freelocale(locale);
  return result(finish_file(fd, dest_path, cancel_flag, status), err, cap);
}
