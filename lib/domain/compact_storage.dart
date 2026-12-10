import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:superxd/domain/campus_platform.dart';

// [人工决策-2026-12-05 20:17:06] 运行期本机数据透明压缩与 SQLite 空间回收（参考 Chrome SessionStorage、Telegram 与微信 WCDB 做法）：
// - 大段重复度高的 JSON（课表 100 版历史、成绩缓存、作息、同步记录、学习通课表缓存、私信分享卡片）超过阈值才压，
//   直接以 4 字节魔数头 `SXZ\x01` + zlib 二进制字节存进 SQLite（利用 SQLite 动态类型，免去 Base64 额外 33% 膨胀）；
//   短文本或压完不省空间的保持明文 String，读取时同时兼容旧版明文行与压缩二进制行，解压流式卡死上限防坏包撑爆内存。
// - 本机 JSON/缓存文件超过阈值以 gzip 落盘，读取按 `1f 8b` 魔数自动识别新旧格式。
// - 各 SQLite 库新库开启 `auto_vacuum = INCREMENTAL`，旧库升级压缩释放大量空闲页后一次性转为增量回收并截断 WAL，日常打开按空闲页阈值做毫秒级 `incremental_vacuum`。

const compactTextMinBytes = 256;
const compactMaxExpandedBytes = 16 * 1024 * 1024;
const _magic0 = 0x53; // 'S'
const _magic1 = 0x58; // 'X'
const _magic2 = 0x5A; // 'Z'
const _magic3 = 0x01;

final _zlibEncoder = ZLibCodec(level: 6).encoder;
final _zlibDecoder = ZLibCodec().decoder;
final _gzipEncoder = GZipCodec(level: 6).encoder;
final _gzipDecoder = GZipCodec().decoder;

// 超过阈值且压缩后至少净省 16 字节时返回带 `SXZ\x01` 头的 Uint8List（SQLite 原样存为 BLOB），否则返回原 String。
Object encodeCompactText(String text, {int minBytes = compactTextMinBytes}) {
  if (text.length * 3 < minBytes) return text;
  final raw = utf8.encode(text);
  if (raw.length < minBytes) return text;
  final deflated = _zlibEncoder.convert(raw);
  if (deflated.length + 4 + 16 >= raw.length) return text;
  final out = Uint8List(4 + deflated.length);
  out[0] = _magic0;
  out[1] = _magic1;
  out[2] = _magic2;
  out[3] = _magic3;
  out.setRange(4, out.length, deflated);
  return out;
}

// 兼容明文 String 与 `SXZ\x01` 压缩二进制；解压超过 maxExpandedBytes 立即抛 FormatException。
String decodeCompactText(
  Object? stored, {
  int maxExpandedBytes = compactMaxExpandedBytes,
}) {
  if (stored is String) return stored;
  if (stored is List<int>) {
    if (stored.length < 5 ||
        stored[0] != _magic0 ||
        stored[1] != _magic1 ||
        stored[2] != _magic2 ||
        stored[3] != _magic3) {
      throw const FormatException('invalid compact text header');
    }
    final data = stored is Uint8List
        ? Uint8List.sublistView(stored, 4)
        : Uint8List.fromList(stored.sublist(4));
    return utf8.decode(_decompressBounded(_zlibDecoder, data, maxExpandedBytes));
  }
  throw FormatException('unexpected compact text type: ${stored.runtimeType}');
}

String? decodeCompactTextOrNull(
  Object? stored, {
  int maxExpandedBytes = compactMaxExpandedBytes,
}) => stored == null
    ? null
    : decodeCompactText(stored, maxExpandedBytes: maxExpandedBytes);

// 文件级透明 gzip：超过阈值且变小时输出 gzip 字节，否则保留原字节。
Uint8List encodeCompactFileBytes(
  List<int> raw, {
  int minBytes = compactTextMinBytes,
}) {
  if (raw.length < minBytes) {
    return raw is Uint8List ? raw : Uint8List.fromList(raw);
  }
  final zipped = _gzipEncoder.convert(raw);
  if (zipped.length + 16 >= raw.length) {
    return raw is Uint8List ? raw : Uint8List.fromList(raw);
  }
  return zipped is Uint8List ? zipped : Uint8List.fromList(zipped);
}

// 识别 gzip 魔数 `1f 8b` 自动解压（流式卡死 maxExpandedBytes），非 gzip 按原字节检查上限后返回。
Uint8List decodeCompactFileBytes(
  List<int> bytes, {
  required int maxExpandedBytes,
}) {
  if (bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
    return _decompressBounded(_gzipDecoder, bytes, maxExpandedBytes);
  }
  if (bytes.length > maxExpandedBytes) {
    throw const FormatException('file too large');
  }
  return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
}

Uint8List _decompressBounded(
  Converter<List<int>, List<int>> decoder,
  List<int> input,
  int maxExpandedBytes,
) {
  final builder = BytesBuilder(copy: false);
  final sink = ByteConversionSink.withCallback(( _) {});
  final guarded = _BoundedByteSink(builder, maxExpandedBytes, sink);
  final chunked = decoder.startChunkedConversion(guarded);
  chunked.add(input);
  chunked.close();
  return builder.takeBytes();
}

class _BoundedByteSink extends ByteConversionSinkBase {
  _BoundedByteSink(this._builder, this._limit, this._done);
  final BytesBuilder _builder;
  final int _limit;
  final ByteConversionSink _done;

  @override
  void add(List<int> chunk) {
    if (_builder.length + chunk.length > _limit) {
      throw const FormatException('compressed payload exceeds limit');
    }
    _builder.add(chunk);
  }

  @override
  void close() => _done.close();
}

bool _isMemorySqlitePath(String path) =>
    path == ':memory:' || path.startsWith(':memory:') || path.contains('in_memory');

// 新建空库在启用 WAL 前打开 `auto_vacuum = INCREMENTAL`，随后统一开启 WAL 与 NORMAL 同步。
// HarmonyOS @kit.ArkData relationalStore 系统级默认启用 WAL 且禁止客户端执行此类 SQLite 调优 PRAGMA（实测 Mate 80 Pro Max 报 syntax error），直接跳过。
Future<void> configureCompactSqlite({
  required String path,
  required Future<List<Map<String, Object?>>> Function(String sql) query,
  required Future<void> Function(String sql) execute,
}) async {
  if (_isMemorySqlitePath(path) || campusIsOhos) return;
  final pages = _firstSqliteInt(await query('PRAGMA page_count'));
  if (pages == 0) {
    await execute('PRAGMA auto_vacuum = INCREMENTAL');
  }
  await query('PRAGMA journal_mode = WAL');
  await execute('PRAGMA synchronous = NORMAL');
}

// 在 onOpen（事务外）回收数据库空闲页与过长 WAL：
// - 旧库（auto_vacuum = 0）在迁移压缩释放 >= 128KB 空闲页时一次性开启 INCREMENTAL 并 VACUUM 紧缩磁盘文件；
// - 已开启 INCREMENTAL 的库在空闲页 >= 16 页时做非阻塞的 `incremental_vacuum(256)` 与被动 WAL 检查点。
Future<void> reclaimCompactSqlite({
  required String path,
  required Future<List<Map<String, Object?>>> Function(String sql) query,
  required Future<void> Function(String sql) execute,
}) async {
  if (_isMemorySqlitePath(path) || campusIsOhos) return;
  final freePages = _firstSqliteInt(await query('PRAGMA freelist_count'));
  if (freePages < 16) return;
  final mode = _firstSqliteInt(await query('PRAGMA auto_vacuum'));
  final pageSize = _firstSqliteInt(await query('PRAGMA page_size'));
  final freeBytes = freePages * (pageSize > 0 ? pageSize : 4096);
  if (mode == 0 && freeBytes >= 128 * 1024) {
    await execute('PRAGMA auto_vacuum = INCREMENTAL');
    await execute('VACUUM');
    await query('PRAGMA wal_checkpoint(TRUNCATE)');
    return;
  }
  if (mode == 2) {
    await execute('PRAGMA incremental_vacuum(256)');
    await query('PRAGMA wal_checkpoint(PASSIVE)');
  }
}

int _firstSqliteInt(List<Map<String, Object?>> rows) {
  if (rows.isEmpty || rows.first.isEmpty) return 0;
  final value = rows.first.values.first;
  return value is int ? value : int.tryParse('$value') ?? 0;
}
