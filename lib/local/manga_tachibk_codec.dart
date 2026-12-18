// 依 Mihon e4329370 (Apache-2.0) 备份协议独立实现。
// [人工决策-2026-12-18 17:20:23] 4A 冻结标准包字段。每次只编解码一本，
// 其他元数据独立限额。标准包不执行偏好、不信任仓库、不携带增强档。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_models.dart';

typedef TachibkMetadata = ({Backup metadata, int mangaCount});

final class MangaTachibkCodec {
  const MangaTachibkCodec({this.limits = const BackupLimits()});

  final BackupLimits limits;

  /// 小包的便捷入口，章节较多时从不可变快照逐本供给 [encodeStream]。
  Stream<List<int>> encode(Backup backup, {bool compressed = true}) =>
      _encode(Stream.fromIterable(backup.backupManga), backup, compressed);

  Stream<List<int>> encodeStream(
    Stream<BackupManga> manga, {
    Backup? metadata,
    bool compressed = true,
  }) {
    if (metadata != null && metadata.backupManga.isNotEmpty) {
      throw ArgumentError('元数据不可重复包含漫画');
    }
    return _encode(manga, metadata ?? Backup(), compressed);
  }

  Stream<List<int>> _encode(
    Stream<BackupManga> manga,
    Backup metadata,
    bool compressed,
  ) async* {
    final raw = _plain(manga, metadata);
    if (!compressed) {
      yield* raw;
      return;
    }
    var size = 0;
    await for (final chunk in gzip.encoder.bind(raw)) {
      size += chunk.length;
      _check(size <= limits.maxCompressedBytes);
      yield chunk;
    }
  }

  Stream<List<int>> _plain(Stream<BackupManga> manga, Backup metadata) async* {
    var count = 0;
    var size = 0;
    await for (final entry in manga) {
      _check(++count <= limits.maxManga);
      final w = _Writer(
        _Budget(limits, limits.maxFieldsPerEntry),
        maxBytes: limits.maxEntryBytes + 6, // 顶层 #1 标签及至多五字节长度
      );
      w.message(1, entry, _writeManga);
      final bytes = w.take();
      size += bytes.length;
      _check(size <= limits.maxExpandedBytes);
      yield bytes;
    }
    final w = _Writer(
      _Budget(limits, limits.maxMetadataFields),
      maxBytes: limits.maxMetadataBytes,
    );
    w.messages(2, metadata.backupCategories, _writeCategory);
    w.messages(101, metadata.backupSources, _writeSource);
    w.messages(104, metadata.backupPreferences, _writePreference);
    w.messages(105, metadata.backupSourcePreferences, _writeSourcePreferences);
    w.messages(106, metadata.backupExtensionStores, _writeExtensionStore);
    final bytes = w.take();
    _check(size + bytes.length <= limits.maxExpandedBytes);
    if (bytes.isNotEmpty) yield bytes;
  }

  /// 完整验证所有声明过的字段及压缩尾。无任何写入。
  Future<BackupInspectReport> inspect(Stream<List<int>> input) => decode(input);

  /// onManga 有背压。调用方只能写隔离区，须等整个 Future 成功后再决定是否应用。
  Future<BackupInspectReport> decode(
    Stream<List<int>> input, {
    FutureOr<void> Function(BackupManga)? onManga,
  }) async {
    final data = _Input(limits);
    final sources = <MihonSourceId>{};
    final trackers = <int>{};
    var chapters = 0;
    final result = await _scan(data, input, (reader) async {
      final manga = _readManga(reader);
      sources.add(manga.source);
      _check(sources.length <= limits.maxDistinctIds);
      for (final track in manga.tracking) {
        trackers.add(track.syncId);
        _check(trackers.length <= limits.maxDistinctIds);
      }
      chapters += manga.chapters.length;
      if (onManga != null) await onManga(manga);
    });
    return BackupInspectReport(
      metadata: result.metadata,
      mangaCount: result.mangaCount,
      chapterCount: chapters,
      sourceIds: sources,
      trackerIds: trackers,
      isGzip: data.compressed,
      expandedBytes: data.expandedBytes,
    );
  }

  /// 对应 BackupStream 的跳读计数及追踪投影，只供浏览，不能用来替代完整预检。
  Future<TachibkMetadata> readMetadata(
    Stream<List<int>> input, {
    FutureOr<void> Function(MihonSourceId, String, List<BackupTracking>)?
    onTracking,
  }) => _scan(
    _Input(limits),
    input,
    onTracking == null
        ? null
        : (r) => onTracking(
            MihonSourceId(_must(r.long(1))),
            _must(r.string(2)),
            List.unmodifiable(r.messages(18, _readTracking)),
          ),
  );

  Future<TachibkMetadata> _scan(
    _Input data,
    Stream<List<int>> input,
    FutureOr<void> Function(_Reader)? onEntry,
  ) async {
    final cursor = _StreamCursor(data.unpack(input));
    final metadata = _Budget(limits, limits.maxMetadataFields);
    final categories = <BackupCategory>[];
    final sources = <BackupSource>[];
    final preferences = <BackupPreference>[];
    final sourcePreferences = <BackupSourcePreferences>[];
    final stores = <BackupExtensionStore>[];
    var count = 0;
    var metadataBytes = 0;
    try {
      while (await cursor.available()) {
        final start = cursor.offset;
        final tag = await cursor.varint();
        _validateTag(tag);
        final number = tag >>> 3;
        final wire = tag & 7;
        final known = const {1, 2, 101, 104, 105, 106}.contains(number);
        _check(!known || wire == 2);
        if (number == 1) {
          _check(++count <= limits.maxManga);
        } else {
          metadata.field();
        }
        var length = 0;
        switch (wire) {
          case 0:
            await cursor.varint();
          case 1:
            length = 8;
          case 2:
            length = await cursor.varint();
            _checkLength(length, limits);
          case 5:
            length = 4;
        }
        if (number != 1) {
          metadataBytes += cursor.offset - start + length;
          _check(metadataBytes <= limits.maxMetadataBytes);
        }
        if (!known || (number == 1 && onEntry == null)) {
          await cursor.take(length, skip: true);
          continue;
        }
        final bytes = await cursor.take(length);
        if (number == 1) {
          final budget = _Budget(limits, limits.maxFieldsPerEntry)..field();
          await onEntry!(_Reader(bytes, budget, 1));
          continue;
        }
        final r = _Reader(bytes, metadata, 1);
        switch (number) {
          case 2:
            categories.add(_readCategory(r));
          case 101:
            sources.add(_readSource(r));
          case 104:
            preferences.add(_readPreference(r));
          case 105:
            sourcePreferences.add(_readSourcePreferences(r));
          case 106:
            stores.add(_readExtensionStore(r));
        }
      }
    } finally {
      await cursor.cancel();
    }
    return (
      mangaCount: count,
      metadata: Backup(
        backupCategories: categories,
        backupSources: sources,
        backupPreferences: preferences,
        backupSourcePreferences: sourcePreferences,
        backupExtensionStores: stores,
      ),
    );
  }
}

void _check(bool valid) {
  if (!valid) throw const FormatException('漫画备份无效或超出限额');
}

T _must<T extends Object>(T? value) =>
    value ?? (throw const FormatException('漫画备份缺少必填字段'));

void _validateTag(int tag) {
  _check(tag >= 8 && tag <= 0xffffffff && const {0, 1, 2, 5}.contains(tag & 7));
}

void _checkLength(int length, BackupLimits limits) {
  _check(length >= 0 && length <= 0x7fffffff && length <= limits.maxEntryBytes);
}

final class _Budget {
  _Budget(this.limits, this.remaining);
  final BackupLimits limits;
  int remaining;

  void field() => _check(--remaining >= 0);
}

// 使用逐块拉取的 zlib 接口，避免一次输入就把全部膨胀结果排进流的待发队列。
final class _Input {
  _Input(this.limits);
  final BackupLimits limits;
  bool compressed = false;
  int expandedBytes = 0;

  Stream<Uint8List> unpack(Stream<List<int>> input) async* {
    final cursor = _StreamCursor(input);
    try {
      if (!await cursor.available()) return;
      final prefix = await cursor.take(2);
      if (prefix[0] == 0x7b && const {0x7d, 0x22, 0x0a}.contains(prefix[1])) {
        throw const FormatException('不支持 JSON 漫画备份');
      }
      compressed = prefix[0] == 0x1f && prefix[1] == 0x8b;
      final filter = compressed
          ? RawZLibFilter.inflateFilter(gzip: true)
          : null;
      var trailer = 0;
      var checksum = 0xffffffff;
      var chunk = prefix;
      while (true) {
        if (filter == null) {
          expandedBytes += chunk.length;
          _check(expandedBytes <= limits.maxExpandedBytes);
          yield chunk;
        } else {
          _check(cursor.offset <= limits.maxCompressedBytes);
          for (
            var i = chunk.length > 8 ? chunk.length - 8 : 0;
            i < chunk.length;
            i++
          ) {
            trailer = (trailer >>> 8) | (chunk[i] << 56);
          }
          filter.process(chunk, 0, chunk.length);
          while (true) {
            final part = filter.processed(flush: false);
            if (part == null) break;
            expandedBytes += part.length;
            _check(expandedBytes <= limits.maxExpandedBytes);
            checksum = _crc32(checksum, part);
            yield _bytes(part);
          }
        }
        if (!await cursor.available()) break;
        chunk = await cursor.take(cursor.remaining.clamp(1, 64 << 10));
      }
      if (filter != null) {
        while (true) {
          final part = filter.processed(end: true);
          if (part == null) break;
          expandedBytes += part.length;
          _check(expandedBytes <= limits.maxExpandedBytes);
          checksum = _crc32(checksum, part);
          yield _bytes(part);
        }
        // dart:io 允许提前结束，单个 Gzip 成员必须另核对尾部 CRC32 与 ISIZE。
        _check(
          cursor.offset >= 20 &&
              (trailer & 0xffffffff) == (checksum ^ 0xffffffff) &&
              (trailer >>> 32) == (expandedBytes & 0xffffffff),
        );
      }
    } finally {
      await cursor.cancel();
    }
  }
}

// dart:io 解压不拒绝所有截断，按 RFC 1952 逐块计算尾部校验值。
final _crcTable = List<int>.generate(256, (n) {
  for (var bit = 0; bit < 8; bit++) {
    n = (n >>> 1) ^ (n.isOdd ? 0xedb88320 : 0);
  }
  return n;
}, growable: false);

int _crc32(int checksum, List<int> bytes) {
  for (final byte in bytes) {
    checksum = (checksum >>> 8) ^ _crcTable[(checksum ^ byte) & 255];
  }
  return checksum;
}

Uint8List _bytes(List<int> data) =>
    data is Uint8List ? data : Uint8List.fromList(data);

// 64 位无符号位模式直接落 Dart VM 的有符号 int，负值恰好占十字节。
final class _Varint {
  int value = 0;
  int _shift = 0;
  bool add(int byte) {
    _check((_shift < 63 || byte <= 1) && (_shift == 0 || byte != 0));
    value |= (byte & 127) << _shift;
    _shift += 7;
    return byte < 128;
  }
}

final class _StreamCursor {
  _StreamCursor(Stream<List<int>> input) : _chunks = StreamIterator(input);
  final StreamIterator<List<int>> _chunks;
  List<int> _chunk = const [];
  int _position = 0;
  int offset = 0;

  int get remaining => _chunk.length - _position;
  Future<void> cancel() => _chunks.cancel();

  Future<bool> available() async {
    while (remaining == 0) {
      if (!await _chunks.moveNext()) return false;
      _chunk = _chunks.current;
      _position = 0;
    }
    return true;
  }

  Future<int> varint() async {
    final result = _Varint();
    do {
      if (remaining == 0) _check(await available());
      offset++;
    } while (!result.add(_chunk[_position++]));
    return result.value;
  }

  Future<Uint8List> take(int length, {bool skip = false}) async {
    final result = Uint8List(skip ? 0 : length);
    var copied = 0;
    while (copied < length) {
      if (remaining == 0) _check(await available());
      final n = (length - copied).clamp(1, remaining);
      if (!skip) result.setRange(copied, copied + n, _chunk, _position);
      copied += n;
      _position += n;
      offset += n;
    }
    return result;
  }
}

final class _Writer {
  _Writer(this.budget, {required this.maxBytes, this.depth = 0}) {
    _check(depth <= budget.limits.maxDepth);
  }

  final _Budget budget;
  final int maxBytes;
  final int depth;
  final _data = BytesBuilder();

  Uint8List take() {
    _check(_data.length <= maxBytes);
    return _data.takeBytes();
  }

  void _varint(int n) {
    while ((n & ~127) != 0) {
      _data.addByte((n & 127) | 128);
      n = n >>> 7;
    }
    _data.addByte(n);
    _check(_data.length <= maxBytes);
  }

  void _tag(int n, int type) {
    budget.field();
    _varint((n << 3) | type);
  }

  void long(int n, int? value) {
    if (value == null) return;
    _tag(n, 0);
    _varint(value);
  }

  void int32(int n, int? value) {
    if (value == null) return;
    _check(value == value.toSigned(32));
    long(n, value);
  }

  void boolean(int n, bool? value) {
    if (value != null) long(n, value ? 1 : 0);
  }

  void float(int n, double? value) {
    if (value == null) return;
    _tag(n, 5);
    final raw = ByteData(4)..setFloat32(0, value, Endian.little);
    _data.add(raw.buffer.asUint8List());
  }

  void double64(int n, double? value) {
    if (value == null) return;
    _tag(n, 1);
    final raw = ByteData(8)..setFloat64(0, value, Endian.little);
    _data.add(raw.buffer.asUint8List());
  }

  void bytes(int n, List<int>? value) {
    if (value == null) return;
    _checkLength(value.length, budget.limits);
    _tag(n, 2);
    _varint(value.length);
    _check(value.length <= maxBytes - _data.length);
    _data.add(value);
  }

  void string(int n, String? value) {
    if (value == null) return;
    _check(value.length <= maxBytes - _data.length);
    bytes(n, utf8.encode(value));
  }

  void strings(int n, Iterable<String> values) {
    for (final value in values) {
      string(n, value);
    }
  }

  void message<T>(int n, T value, void Function(_Writer, T) write) {
    final child = _Writer(
      budget,
      maxBytes: budget.limits.maxEntryBytes,
      depth: depth + 1,
    );
    write(child, value);
    bytes(n, child.take());
  }

  void messages<T>(int n, Iterable<T> values, void Function(_Writer, T) write) {
    for (final value in values) {
      message(n, value, write);
    }
  }
}

final class _Cursor {
  _Cursor(this.data);
  final Uint8List data;
  int position = 0;

  bool get more => position < data.length;

  int varint() {
    final result = _Varint();
    do {
      _check(more);
    } while (!result.add(data[position++]));
    return result.value;
  }

  Uint8List take(int length) {
    _check(length <= data.length - position);
    final start = position;
    position += length;
    return Uint8List.sublistView(data, start, position);
  }
}

typedef _Field = ({int wire, Object value});

final class _Reader {
  _Reader(Uint8List bytes, this.budget, this.depth) {
    _check(depth <= budget.limits.maxDepth);
    final cursor = _Cursor(bytes);
    while (cursor.more) {
      budget.field();
      final tag = cursor.varint();
      _validateTag(tag);
      final wire = tag & 7;
      final Object value;
      if (wire == 0) {
        value = cursor.varint();
      } else if (wire == 2) {
        final length = cursor.varint();
        _checkLength(length, budget.limits);
        value = cursor.take(length);
      } else {
        value = cursor.take(wire == 1 ? 8 : 4);
      }
      (_fields[tag >>> 3] ??= []).add((wire: wire, value: value));
    }
  }

  final _Budget budget;
  final int depth;
  final _fields = <int, List<_Field>>{};

  T? _one<T>(int n, int wire) {
    final values = _fields[n];
    if (values == null) return null;
    _check(values.length == 1 && values.single.wire == wire);
    return values.single.value as T;
  }

  int? long(int n) => _one<int>(n, 0);

  int? int32(int n) {
    final value = long(n);
    if (value == null) return null;
    _check(value >= -0x80000000 && value <= 0xffffffff);
    return value.toSigned(32);
  }

  bool? boolean(int n) => switch (long(n)) {
    null => null,
    0 => false,
    1 => true,
    _ => throw const FormatException('漫画备份布尔值无效'),
  };

  double? float(int n) {
    final value = _one<Uint8List>(n, 5);
    return value == null
        ? null
        : ByteData.sublistView(value).getFloat32(0, Endian.little);
  }

  double? double64(int n) {
    final value = _one<Uint8List>(n, 1);
    return value == null
        ? null
        : ByteData.sublistView(value).getFloat64(0, Endian.little);
  }

  Uint8List? bytes(int n) => _one<Uint8List>(n, 2);

  String? string(int n) {
    final value = bytes(n);
    return value == null ? null : _decodeUtf8(value);
  }

  Iterable<Uint8List> _repeated(int n) sync* {
    for (final field in _fields[n] ?? const <_Field>[]) {
      _check(field.wire == 2);
      yield field.value as Uint8List;
    }
  }

  Iterable<String> strings(int n) => _repeated(n).map(_decodeUtf8);

  Iterable<int> longs(int n) sync* {
    for (final field in _fields[n] ?? const <_Field>[]) {
      if (field.wire == 0) {
        yield field.value as int;
      } else {
        // 兼收紧凑的数值列表。导出仍逐个写 #17。
        _check(field.wire == 2);
        final cursor = _Cursor(field.value as Uint8List);
        while (cursor.more) {
          budget.field();
          yield cursor.varint();
        }
      }
    }
  }

  _Reader message(int n) => _Reader(_must(bytes(n)), budget, depth + 1);

  Iterable<T> messages<T>(int n, T Function(_Reader) read) =>
      _repeated(n).map((v) => read(_Reader(v, budget, depth + 1)));
}

String _decodeUtf8(List<int> value) {
  try {
    // Dart 的文本解码器会去掉开头的 BOM，Protobuf 字符串里的 U+FEFF 属于字段值。
    final text = utf8.decode(value);
    if (value.length >= 3 &&
        value[0] == 0xef &&
        value[1] == 0xbb &&
        value[2] == 0xbf) {
      return '\ufeff$text';
    }
    return text;
  } on FormatException {
    // 原始异常的 source 可能含私有偏好或签名键。
    throw const FormatException('漫画备份文字编码无效');
  }
}

// 字段号沿用 Kotlin @ProtoNumber，空洞为历史字段，不能重新分配。
void _writeCategory(_Writer w, BackupCategory v) {
  w.string(1, v.name);
  w.long(2, v.orderInFile);
  w.long(3, v.idInFile);
  w.long(100, v.flagsInFile);
}

BackupCategory _readCategory(_Reader r) => BackupCategory(
  name: _must(r.string(1)),
  order: r.long(2),
  id: r.long(3),
  flags: r.long(100),
);

void _writeChapter(_Writer w, BackupChapter v) {
  w.string(1, v.url);
  w.string(2, v.name);
  w.string(3, v.scanlator);
  w.boolean(4, v.readInFile);
  w.boolean(5, v.bookmarkInFile);
  w.long(6, v.lastPageReadInFile);
  w.long(7, v.dateFetchInFile);
  w.long(8, v.dateUploadInFile);
  w.float(9, v.chapterNumberInFile);
  w.long(10, v.sourceOrderInFile);
  w.bytes(13, v.memoInFile);
  w.string(14, v.volume);
  w.string(15, v.number);
  w.strings(16, v.scanlators);
  w.string(17, v.language);
  w.int32(18, v.contentAccessInFile);
  w.string(19, v.note);
  w.long(20, v.unlockAt);
  w.string(21, v.thumbnailUrl);
  w.double64(22, v.thumbnailAspectRatioInFile);
  w.long(23, v.views);
  w.long(24, v.likes);
  w.boolean(25, v.hasMusicInFile);
}

BackupChapter _readChapter(_Reader r) => BackupChapter(
  url: _must(r.string(1)),
  name: _must(r.string(2)),
  scanlator: r.string(3),
  read: r.boolean(4),
  bookmark: r.boolean(5),
  lastPageRead: r.long(6),
  dateFetch: r.long(7),
  dateUpload: r.long(8),
  chapterNumber: r.float(9),
  sourceOrder: r.long(10),
  memo: r.bytes(13),
  volume: r.string(14),
  number: r.string(15),
  scanlators: r.strings(16),
  language: r.string(17),
  contentAccess: r.int32(18),
  note: r.string(19),
  unlockAt: r.long(20),
  thumbnailUrl: r.string(21),
  thumbnailAspectRatio: r.double64(22),
  views: r.long(23),
  likes: r.long(24),
  hasMusic: r.boolean(25),
);

void _writeExtensionStore(_Writer w, BackupExtensionStore v) {
  w.string(1, v.indexUrl);
  w.string(2, v.name);
  w.string(3, v.badgeLabel);
  w.string(4, v.contactWebsite);
  w.string(5, v.signingKey);
  w.string(6, v.contactDiscord);
  w.boolean(7, v.isLegacy);
  w.string(8, v.extensionListUrl);
  w.string(9, v.iconUrl);
}

BackupExtensionStore _readExtensionStore(_Reader r) => BackupExtensionStore(
  indexUrl: _must(r.string(1)),
  name: _must(r.string(2)),
  badgeLabel: r.string(3),
  contactWebsite: _must(r.string(4)),
  signingKey: _must(r.string(5)),
  contactDiscord: r.string(6),
  isLegacy: r.boolean(7),
  extensionListUrl: r.string(8),
  iconUrl: r.string(9),
);

void _writeExternalLink(_Writer w, BackupExternalLink v) {
  w.string(1, v.label);
  w.string(2, v.url);
  w.string(3, v.language);
}

BackupExternalLink _readExternalLink(_Reader r) => BackupExternalLink(
  label: _must(r.string(1)),
  url: _must(r.string(2)),
  language: r.string(3),
);

void _writeExtraInfo(_Writer w, BackupExtraInfo v) {
  w.string(1, v.label);
  w.string(2, v.value);
}

BackupExtraInfo _readExtraInfo(_Reader r) =>
    BackupExtraInfo(label: _must(r.string(1)), value: _must(r.string(2)));

void _writeHistory(_Writer w, BackupHistory v) {
  w.string(1, v.url);
  w.long(2, v.lastRead);
  w.long(3, v.readDurationInFile);
}

BackupHistory _readHistory(_Reader r) => BackupHistory(
  url: _must(r.string(1)),
  lastRead: _must(r.long(2)),
  readDuration: r.long(3),
);

void _writeManga(_Writer w, BackupManga v) {
  w.long(1, v.source.value);
  w.string(2, v.url);
  w.string(3, v.titleInFile);
  w.string(4, v.artist);
  w.string(5, v.author);
  w.string(6, v.description);
  w.strings(7, v.genre);
  w.int32(8, v.statusInFile);
  w.string(9, v.thumbnailUrl);
  w.long(13, v.dateAddedInFile);
  w.int32(14, v.viewerInFile);
  w.messages(16, v.chapters, _writeChapter);
  for (final id in v.categories) {
    w.long(17, id);
  }
  w.messages(18, v.tracking, _writeTracking);
  w.boolean(100, v.favoriteInFile);
  w.int32(101, v.chapterFlagsInFile);
  w.int32(103, v.viewerFlags);
  w.messages(104, v.history, _writeHistory);
  w.int32(105, switch (v.updateStrategyInFile) {
    null => null,
    UpdateStrategy.alwaysUpdate => 0,
    UpdateStrategy.onlyFetchOnce => 1,
  });
  w.long(107, v.favoriteModifiedAt);
  w.strings(108, v.excludedScanlators);
  w.string(110, v.notesInFile);
  w.boolean(111, v.initializedInFile);
  w.bytes(112, v.memoInFile);
  w.long(113, v.nextUpdateInFile);
  w.strings(114, v.altTitles);
  w.string(115, v.banner);
  w.string(116, v.language);
  w.int32(117, v.contentRating);
  w.int32(118, v.score);
  w.int32(119, v.readingMode);
  w.int32(120, v.votes);
  w.string(121, v.originalLanguage);
  w.messages(122, v.externalLinks, _writeExternalLink);
  w.messages(123, v.trackers.entries, _writeTrackerEntry);
  w.long(124, v.views);
  w.long(125, v.likes);
  w.long(126, v.followers);
  w.messages(127, v.extraInfo, _writeExtraInfo);
}

BackupManga _readManga(_Reader r) => BackupManga(
  source: MihonSourceId(_must(r.long(1))),
  url: _must(r.string(2)),
  title: r.string(3),
  artist: r.string(4),
  author: r.string(5),
  description: r.string(6),
  genre: r.strings(7),
  status: r.int32(8),
  thumbnailUrl: r.string(9),
  dateAdded: r.long(13),
  viewer: r.int32(14),
  chapters: r.messages(16, _readChapter),
  categories: r.longs(17),
  tracking: r.messages(18, _readTracking),
  favorite: r.boolean(100),
  chapterFlags: r.int32(101),
  viewerFlags: r.int32(103),
  history: r.messages(104, _readHistory),
  updateStrategy: switch (r.int32(105)) {
    null => null,
    0 => UpdateStrategy.alwaysUpdate,
    1 => UpdateStrategy.onlyFetchOnce,
    _ => throw const FormatException('漫画更新策略无效'),
  },
  favoriteModifiedAt: r.long(107),
  excludedScanlators: r.strings(108),
  notes: r.string(110),
  initialized: r.boolean(111),
  memo: r.bytes(112),
  nextUpdate: r.long(113),
  altTitles: r.strings(114),
  banner: r.string(115),
  language: r.string(116),
  contentRating: r.int32(117),
  score: r.int32(118),
  readingMode: r.int32(119),
  votes: r.int32(120),
  originalLanguage: r.string(121),
  externalLinks: r.messages(122, _readExternalLink),
  trackers: Map.fromEntries(r.messages(123, _readTrackerEntry)),
  views: r.long(124),
  likes: r.long(125),
  followers: r.long(126),
  extraInfo: r.messages(127, _readExtraInfo),
);

void _writePreference(_Writer w, BackupPreference v) {
  w.string(1, v.key);
  w.message(2, v.value, _writeValue);
}

BackupPreference _readPreference(_Reader r) =>
    BackupPreference(key: _must(r.string(1)), value: _readValue(r.message(2)));

void _writeSourcePreferences(_Writer w, BackupSourcePreferences v) {
  w.string(1, v.sourceKey);
  w.messages(2, v.prefs, _writePreference);
}

BackupSourcePreferences _readSourcePreferences(_Reader r) =>
    BackupSourcePreferences(
      sourceKey: _must(r.string(1)),
      prefs: r.messages(2, _readPreference),
    );

void _writeSource(_Writer w, BackupSource v) {
  w.string(1, v.nameInFile);
  w.long(2, v.sourceId.value);
  w.string(3, v.languageInFile);
}

BackupSource _readSource(_Reader r) => BackupSource(
  name: r.string(1),
  sourceId: MihonSourceId(_must(r.long(2))),
  language: r.string(3),
);

void _writeTracking(_Writer w, BackupTracking v) {
  w.int32(1, v.syncId);
  w.long(2, v.libraryId);
  w.int32(3, v.mediaIdIntInFile);
  w.string(4, v.trackingUrlInFile);
  w.string(5, v.titleInFile);
  w.float(6, v.lastChapterReadInFile);
  w.int32(7, v.totalChaptersInFile);
  w.float(8, v.scoreInFile);
  w.int32(9, v.statusInFile);
  w.long(10, v.startedReadingDateInFile);
  w.long(11, v.finishedReadingDateInFile);
  w.boolean(12, v.privateInFile);
  w.long(100, v.mediaIdInFile);
}

BackupTracking _readTracking(_Reader r) => BackupTracking(
  syncId: _must(r.int32(1)),
  libraryId: _must(r.long(2)),
  mediaIdInt: r.int32(3),
  trackingUrl: r.string(4),
  title: r.string(5),
  lastChapterRead: r.float(6),
  totalChapters: r.int32(7),
  score: r.float(8),
  status: r.int32(9),
  startedReadingDate: r.long(10),
  finishedReadingDate: r.long(11),
  private: r.boolean(12),
  mediaId: r.long(100),
);

void _writeTrackerEntry(_Writer w, MapEntry<String, String> entry) {
  w.string(1, entry.key);
  w.string(2, entry.value);
}

MapEntry<String, String> _readTrackerEntry(_Reader r) =>
    MapEntry(_must(r.string(1)), _must(r.string(2)));

// Kotlin sealed 多态外壳为 #1 全名、#2 独立子消息。
// 显式使用稳定的序列名，避免 release 混淆修改运行时类型名。
const _prefix = 'eu.kanade.tachiyomi.data.backup.models.';
const _intType = '${_prefix}IntPreferenceValue';
const _longType = '${_prefix}LongPreferenceValue';
const _floatType = '${_prefix}FloatPreferenceValue';
const _stringType = '${_prefix}StringPreferenceValue';
const _boolType = '${_prefix}BooleanPreferenceValue';
const _setType = '${_prefix}StringSetPreferenceValue';

void _writeValue(_Writer w, PreferenceValue v) {
  void emit<T>(String name, T value, void Function(_Writer, T) write) {
    w.string(1, name);
    w.message(2, value, write);
  }

  switch (v) {
    case IntPreferenceValue():
      emit(_intType, v.value, (w, x) => w.int32(1, x));
    case LongPreferenceValue():
      emit(_longType, v.value, (w, x) => w.long(1, x));
    case FloatPreferenceValue():
      emit(_floatType, v.value, (w, x) => w.float(1, x));
    case StringPreferenceValue():
      emit(_stringType, v.value, (w, x) => w.string(1, x));
    case BooleanPreferenceValue():
      emit(_boolType, v.value, (w, x) => w.boolean(1, x));
    case StringSetPreferenceValue():
      emit(_setType, v.value, (w, x) => w.strings(1, x));
  }
}

PreferenceValue _readValue(_Reader r) {
  final v = r.message(2);
  return switch (r.string(1)) {
    _intType => IntPreferenceValue(_must(v.int32(1))),
    _longType => LongPreferenceValue(_must(v.long(1))),
    _floatType => FloatPreferenceValue(_must(v.float(1))),
    _stringType => StringPreferenceValue(_must(v.string(1))),
    _boolType => BooleanPreferenceValue(_must(v.boolean(1))),
    _setType => StringSetPreferenceValue(v.strings(1)),
    _ => throw const FormatException('漫画备份偏好类型无效'),
  };
}
