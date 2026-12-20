import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, CompressionType, ZipEncoder;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

import 'manga_native_image_support.dart';

const bridge = MangaNativeBridge();
File fixture(String name) => File('test/fixtures/manga_native/$name');

Matcher failure(MangaNativeStatus status) =>
    throwsA(isA<MangaNativeException>().having((e) => e.status, 'status', status));

MangaRequest _request({
  Future<void>? cancel,
  Duration timeout = const Duration(seconds: 15),
  int session = 1,
  int authorization = 2,
}) => MangaRequest(
  requestId: 'read',
  sessionGeneration: session,
  authorizationGeneration: authorization,
  purpose: MangaPurpose.read,
  userInitiated: true,
  timeout: timeout,
  cancel: cancel ?? Completer<void>().future,
);

Future<Directory> _temporaryDirectory() async {
  final temp = await Directory.systemTemp.createTemp('manga-test-');
  addTearDown(() => temp.delete(recursive: true));
  return temp;
}

void main() {
  test('原生 ABI 版本和全部归档、图像能力位正确', () {
    expect(bridge.abiVersion, 1);
    expect(bridge.supportedFormats & 0x7ff, 0x7ff);
    expect(MangaNativeFormat.values.map((format) => format.mask), List.generate(11, (i) => 1 << i));
  });

  for (final name in ['page.zip', 'page.tar', 'page.7z', 'legacy.rar', 'page.rar']) {
    test('$name 列表与两种提取均还原原始 PNG，文件只读且不覆盖已有文件', () async {
      final temp = await _temporaryDirectory();
      final path = fixture(name).path;
      final page = fixture('page.png').readAsBytesSync();
      final entry = bridge.listFile(path).single;
      expect(entry, (index: 0, name: 'page.png', size: page.length));
      expect(bridge.extractEntryToMemory(path, entry.index), page);
      final dest = File('${temp.path}/page');
      expect(bridge.extractEntryToFile(path, entry.index, dest.path), page.length);
      expect(dest.statSync().mode & 0x1ff, 0x100);
      expect(() => bridge.extractEntryToFile(path, entry.index, dest.path), failure(MangaNativeStatus.io));
      expect(dest.readAsBytesSync(), page);
    });
  }

  test('非归档输入在打开阶段返回损坏，不查询未初始化的加密状态', () {
    final path = fixture('page.png').path;
    expect(() => bridge.listFile(path), failure(MangaNativeStatus.corrupt));
    expect(() => bridge.extractEntryToMemory(path, 0), failure(MangaNativeStatus.corrupt));
  });

  test('拒绝危险路径、链接、设备和加密条目，不留下提取文件', () async {
    final temp = await _temporaryDirectory();
    for (final name in [
      'traversal.zip',
      'backslash.zip',
      'absolute.zip',
      'symlink.tar',
      'hardlink.tar',
      'device.tar',
      'encrypted.zip',
    ]) {
      final path = fixture(name).path;
      final status = name == 'encrypted.zip' ? MangaNativeStatus.encryptedArchive : MangaNativeStatus.unsafePath;
      expect(() => bridge.listFile(path), failure(status), reason: name);
      expect(() => bridge.extractEntryToMemory(path, 0), failure(status), reason: name);
      expect(() => bridge.extractEntryToFile(path, 0, '${temp.path}/out'), failure(status), reason: name);
      expect(temp.listSync(), isEmpty);
    }
  });

  test('写入 ZIP Store 后可按原始索引重开 CBZ，保留 UTF-8 名称并拒绝危险路径', () async {
    final temp = await _temporaryDirectory();
    final file = File('${temp.path}/book.cbz');
    final png = fixture('page.png').readAsBytesSync();
    final jpg = fixture('page.jpg').readAsBytesSync();
    final pages = [(name: '第1章/01.png', data: png), (name: '第1章/02.jpg', data: jpg)];
    bridge.writeCbz(file.path, pages);
    expect(file.readAsBytesSync().sublist(8, 10), [0, 0]);
    final entries = bridge.listFile(file.path);
    expect(entries.map((e) => e.name), pages.map((e) => e.name));
    expect(bridge.extractEntryToMemory(file.path, entries.last.index), jpg);
    expect(() => bridge.writeCbz(file.path, pages), failure(MangaNativeStatus.io));
    final dest = File('${temp.path}/bad.cbz');
    for (final name in ['../01.png', 'x/../01.png', r'..\01.png', '/01.png', 'C:/01.png']) {
      expect(
        () => bridge.writeCbz(dest.path, [pages.first, (name: name, data: jpg)]),
        failure(MangaNativeStatus.unsafePath),
      );
      expect(dest.existsSync(), isFalse);
    }
    expect(() => bridge.listFile('${file.path}\x00suffix'), failure(MangaNativeStatus.invalidArgument));
    expect(
      () => bridge.writeCbz(dest.path, [(name: 'ok\x00bad', data: png)]),
      failure(MangaNativeStatus.invalidArgument),
    );
    expect(dest.existsSync(), isFalse);
  });

  test('归档总量、条目数与名称检查覆盖全包，目标页另受请求字节数限制', () {
    final path = fixture('multi.zip').path;
    final png = fixture('page.png').readAsBytesSync();
    final jpg = fixture('page.jpg').readAsBytesSync();
    for (final limits in [
      const MangaArchiveLimits(maxEntries: 1),
      const MangaArchiveLimits(maxEntryNameBytes: 5),
      MangaArchiveLimits(maxEntryBytes: jpg.length - 1),
      MangaArchiveLimits(maxTotalUncompressedBytes: png.length + jpg.length - 1),
    ]) {
      expect(() => bridge.listFile(path, limits: limits), failure(MangaNativeStatus.limitExceeded));
      expect(() => bridge.extractEntryToMemory(path, 0, limits: limits), failure(MangaNativeStatus.limitExceeded));
    }
    final limits = MangaArchiveLimits(maxExtractBytes: png.length);
    expect(bridge.extractEntryToMemory(path, 0, limits: limits), png);
    expect(() => bridge.extractEntryToMemory(path, 1, limits: limits), failure(MangaNativeStatus.limitExceeded));
    expect(() => bridge.extractEntryToMemory(path, 2), failure(MangaNativeStatus.notFound));
    expect(() => bridge.extractEntryToMemory(path, 0x100000000), throwsRangeError);
    expect(() => bridge.listFile(path, limits: const MangaArchiveLimits(maxEntryBytes: -1)), throwsRangeError);
  });

  test('原生 worker 共享原子取消标志，读取和解码确认停止后再回收', () async {
    final temp = await _temporaryDirectory();
    final worker = MangaNativeWorker();
    final ready = ReceivePort();
    addTearDown(ready.close);
    final result = _tryCancelled(worker, ready.sendPort, '${temp.path}/out');
    await ready.first;
    worker.cancel();
    expect(await result, List.filled(6, MangaNativeStatus.cancelled));
    expect(temp.listSync(), isEmpty);
    worker.cancel();
    await expectLater(worker.run((bridge) => bridge.abiVersion), throwsStateError);
  });

  test('归档租约隔离授权与会话，副本只读，按魔数探测并在 worker 解码', () async {
    final temp = await _temporaryDirectory();
    final adapter = MangaNativeArchiveAdapter(
      resolveArchive: (request, handle) {
        expect(handle, 'book');
        return fixture('multi.zip');
      },
      temporaryDirectory: temp,
    );
    final MangaArchivePort port = adapter;
    final request = _request();
    final batch = await port.list(request, 'book');
    expect(batch.complete, isTrue);
    expect(batch.revision, isNotEmpty);
    expect(batch.items.map((item) => item.displayName), ['01.png', '02.jpg']);
    final png = fixture('page.png').readAsBytesSync();
    final id = batch.items.first.entryId;
    await expectLater(
      port.open(request, 'book', id, maxBytes: png.length - 1),
      failure(MangaNativeStatus.limitExceeded),
    );
    expect(temp.listSync(), isEmpty);
    final lease = await port.open(request, 'book', id, maxBytes: png.length);
    expect(lease.opaqueHandle, isNot(contains('/')));
    expect(lease.length, png.length);
    expect(lease.digest, sha256.convert(png).toString());
    expect(lease.mime, 'image/png');
    final copy = temp.listSync(recursive: true).whereType<File>().single;
    expect(copy.readAsBytesSync(), png);
    expect(copy.statSync().mode & 0x1ff, 0x100);
    expect((await adapter.images.probe(request, lease)).format, MangaNativeFormat.png);
    final tile = await adapter.images.decodeTile(
      request,
      lease,
      const MangaTileRequest(x: 1, y: 1, width: 1, height: 1),
    );
    expect(tile.pixels, [200, 100, 50, 128]);
    for (final stale in [_request(session: 2), _request(authorization: 3)]) {
      await expectLater(adapter.images.probe(stale, lease), failure(MangaNativeStatus.notFound));
    }
    await Future.wait([lease.close(), lease.close()]);
    expect(temp.listSync(), isEmpty);
    await expectLater(adapter.images.probe(request, lease), failure(MangaNativeStatus.notFound));
  });

  test('元数据可按普通文件打开，损坏的图像保留失败状态并清理临时页', () async {
    final temp = await _temporaryDirectory();
    final cbz = File('${temp.path}/book.cbz');
    final metadata = Uint8List.fromList('<ComicInfo/>'.codeUnits);
    bridge.writeCbz(cbz.path, [
      (name: 'ComicInfo.xml', data: metadata),
      (name: 'damaged.png', data: fixture('page.png').readAsBytesSync().sublist(0, 16)),
    ]);
    final adapter = MangaNativeArchiveAdapter(resolveArchive: (_, _) => cbz, temporaryDirectory: temp);
    final request = _request();
    final list = await adapter.list(request, 'book');
    final lease = await adapter.open(request, 'book', list.items.first.entryId, maxBytes: 1024);
    expect(lease.mime, 'application/octet-stream');
    expect(lease.digest, sha256.convert(metadata).toString());
    await expectLater(adapter.images.probe(request, lease), failure(MangaNativeStatus.unsupported));
    await lease.close();
    await expectLater(
      adapter.open(request, 'book', list.items.last.entryId, maxBytes: 1024),
      failure(MangaNativeStatus.corrupt),
    );
    expect(temp.listSync().single.path, cbz.path);
  });

  test('列出与提取期间归档授权变化，丢弃过期结果并收回临时文件', () async {
    final temp = await _temporaryDirectory();
    var archive = 'page.zip';
    final adapter = MangaNativeArchiveAdapter(resolveArchive: (_, _) => fixture(archive), temporaryDirectory: temp);
    final request = _request();
    final listing = adapter.list(request, 'book');
    archive = 'multi.zip';
    await expectLater(listing, failure(MangaNativeStatus.notFound));
    final batch = await adapter.list(request, 'book');
    final opening = adapter.open(request, 'book', batch.items.first.entryId, maxBytes: 4096);
    archive = 'page.zip';
    await expectLater(opening, failure(MangaNativeStatus.notFound));
    expect(temp.listSync(), isEmpty);
  });

  test('取消请求收回已交付的只读租约，超时与过期条目均不残留副本', () async {
    final temp = await _temporaryDirectory();
    final adapter = MangaNativeArchiveAdapter(resolveArchive: (_, handle) => fixture(handle), temporaryDirectory: temp);
    final cancel = Completer<void>();
    final request = _request(cancel: cancel.future);
    final batch = await adapter.list(request, 'page.zip');
    final id = batch.items.single.entryId;
    final page = await adapter.open(request, 'page.zip', id, maxBytes: 4096);
    expect(temp.listSync(), isNotEmpty);
    cancel.complete();
    await Future<void>.delayed(Duration.zero);
    await expectLater(adapter.images.probe(_request(), page), failure(MangaNativeStatus.notFound));
    await page.close();
    expect(temp.listSync(), isEmpty);
    await expectLater(adapter.open(request, 'page.zip', id, maxBytes: 4096), failure(MangaNativeStatus.cancelled));
    await expectLater(adapter.list(request, 'page.zip'), failure(MangaNativeStatus.cancelled));
    await expectLater(adapter.open(_request(), 'page.tar', id, maxBytes: 4096), failure(MangaNativeStatus.notFound));
    await expectLater(
      adapter.open(_request(timeout: Duration.zero), 'page.zip', id, maxBytes: 4096),
      throwsA(isA<TimeoutException>()),
    );
    expect(temp.listSync(), isEmpty);
  });

  zipTests();
  imageTests();
  descrambleTests();
}

// 测试归档由 ZipEncoder 或 multi.zip 提供，按 EOCD 定位待修改的中央目录记录。
ByteData _zipHeader(Uint8List bytes, int index, {int commentLength = 0}) {
  final view = ByteData.sublistView(bytes);
  var offset = view.getUint32(bytes.length - commentLength - 6, Endian.little);
  for (var i = 0; i < index; i++) {
    int length(int field) => view.getUint16(offset + field, Endian.little);
    offset += 46 + length(28) + length(30) + length(32);
  }
  expect(view.getUint32(offset, Endian.little), 0x02014b50);
  return ByteData.sublistView(bytes, offset);
}

void _rejectZipPage(File zip, int index, MangaNativeStatus status, {
  MangaArchiveLimits limits = const MangaArchiveLimits(),
}) {
  final out = File('${zip.path}.page');
  expect(() => bridge.extractEntryToMemory(zip.path, index, limits: limits), failure(status));
  expect(() => bridge.extractEntryToFile(zip.path, index, out.path, limits: limits), failure(status));
  expect(out.existsSync(), isFalse);
}

void zipTests() {
  for (final (name, method) in [('Store', CompressionType.none), ('Deflate', CompressionType.deflate)]) {
    test('ZIP $name 按原始索引跨块提取末页，跳过注释内伪 EOCD 并核验 CRC', () async {
      final temp = await _temporaryDirectory();
      final random = Random(17);
      final data = Uint8List((128 << 10) + 17);
      for (var i = 0; i < data.length; i++) {
        data[i] = random.nextInt(256);
      }
      const comment = 'PK\x05\x06abcdefghijklmnopqrstuv';
      final archive = Archive()
        ..comment = comment
        ..add(ArchiveFile.directory('pages/'))
        ..add(ArchiveFile.string('pages/1', 'one')..compression = method)
        ..add(ArchiveFile.bytes('pages/2', data)..compression = method);
      final bytes = ZipEncoder().encodeBytes(archive);
      final header = _zipHeader(bytes, 2, commentLength: comment.length);
      expect(header.getUint16(10, Endian.little), method == CompressionType.none ? 0 : 8);
      expect(header.getUint32(20, Endian.little), greaterThan(128 << 10));
      final zip = File('${temp.path}/book.zip')..writeAsBytesSync(bytes);
      expect(bridge.listFile(zip.path), [
        (index: 1, name: 'pages/1', size: 3),
        (index: 2, name: 'pages/2', size: data.length),
      ]);
      _rejectZipPage(zip, 0, MangaNativeStatus.notFound);
      expect(bridge.extractEntryToMemory(zip.path, 2), data);
      final out = File('${temp.path}/page');
      expect(bridge.extractEntryToFile(zip.path, 2, out.path), data.length);
      expect(out.readAsBytesSync(), data);
      // 让两处声明一致但与实际内容不同，避免只测到头部交叉校验。
      final local = header.getUint32(42, Endian.little);
      final crc = header.getUint32(16, Endian.little) ^ 1;
      header.setUint32(16, crc, Endian.little);
      ByteData.sublistView(bytes).setUint32(local + 14, crc, Endian.little);
      zip.writeAsBytesSync(bytes);
      _rejectZipPage(zip, 2, MangaNativeStatus.corrupt);
      expect(bridge.extractEntryToMemory(zip.path, 1), 'one'.codeUnits);
    });
  }

  test('ZIP 取首页仍检查末条中央目录中的路径、Unix 类型、加密位与展开上限', () async {
    final temp = await _temporaryDirectory();
    final zip = File('${temp.path}/book.zip');
    void check(MangaNativeStatus status, void Function(ByteData) mutate) {
      final bytes = fixture('multi.zip').readAsBytesSync();
      mutate(_zipHeader(bytes, 1));
      zip.writeAsBytesSync(bytes);
      expect(() => bridge.listFile(zip.path), failure(status));
      _rejectZipPage(zip, 0, status);
    }

    for (final mode in [0xa000, 0x2000, 0x1000]) {
      check(MangaNativeStatus.unsafePath, (h) => h.setUint16(40, mode, Endian.little));
    }
    check(MangaNativeStatus.unsafePath, (h) => h.setUint8(47, 0));
    check(MangaNativeStatus.corrupt, (h) {
      h.setUint16(8, 0x0800, Endian.little);
      h.setUint32(46, 0xf4908080); // 超出 Unicode 码点范围。
    });
    check(MangaNativeStatus.unsafePath, (h) {
      h.setUint16(46, 0x2e2e);
      h.setUint8(48, 0x2f);
    });
    for (final flags in [1, 0x40]) {
      check(MangaNativeStatus.encryptedArchive, (h) => h.setUint16(8, flags, Endian.little));
    }
    check(MangaNativeStatus.limitExceeded, (h) => h.setUint32(24, (64 << 20) + 1, Endian.little));
  });

  test('ZIP 只读取目标页本地头，拒绝签名损坏、方法冲突、校验不符与数据越界', () async {
    final temp = await _temporaryDirectory();
    final zip = File('${temp.path}/book.zip');
    for (final (field, value) in [(0, 0), (8, 0), (14, 1), (18, 1), (22, 1), (28, 0xffff)]) {
      final bytes = fixture('multi.zip').readAsBytesSync();
      final local = _zipHeader(bytes, 1).getUint32(42, Endian.little);
      ByteData.sublistView(bytes).setUint16(local + field, value, Endian.little);
      zip.writeAsBytesSync(bytes);
      expect(bridge.listFile(zip.path), hasLength(2));
      expect(bridge.extractEntryToMemory(zip.path, 0), fixture('page.png').readAsBytesSync());
      _rejectZipPage(zip, 1, MangaNativeStatus.corrupt);
    }
  });

  test('ZIP Deflate 拒绝虚报小尺寸的压缩炸弹和截断的压缩流', () async {
    final temp = await _temporaryDirectory();
    final zip = File('${temp.path}/book.zip');
    final bytes = ZipEncoder().encodeBytes(Archive()..add(ArchiveFile.bytes('page', Uint8List(1 << 20))));
    final header = _zipHeader(bytes, 0);
    final local = ByteData.sublistView(bytes);
    header.setUint32(24, 1024, Endian.little);
    local.setUint32(22, 1024, Endian.little);
    zip.writeAsBytesSync(bytes);
    expect(bridge.listFile(zip.path).single.size, 1024);
    _rejectZipPage(zip, 0, MangaNativeStatus.limitExceeded, limits: const MangaArchiveLimits(maxExtractBytes: 1024));
    _rejectZipPage(zip, 0, MangaNativeStatus.corrupt);
    final truncated = header.getUint32(20, Endian.little) - 1;
    header.setUint32(24, 1 << 20, Endian.little);
    local.setUint32(22, 1 << 20, Endian.little);
    header.setUint32(20, truncated, Endian.little);
    local.setUint32(18, truncated, Endian.little);
    zip.writeAsBytesSync(bytes);
    _rejectZipPage(zip, 0, MangaNativeStatus.corrupt);
  });

  test('ZIP 遇未标注编码的非 ASCII 末项，回退时不重复已列出的首页', () async {
    final temp = await _temporaryDirectory();
    final archive = Archive()
      ..add(ArchiveFile.string('01', 'one'))
      ..add(ArchiveFile.string('末页', 'two'));
    final bytes = ZipEncoder().encodeBytes(archive);
    final header = _zipHeader(bytes, 1);
    final local = header.getUint32(42, Endian.little);
    header.setUint16(8, 0, Endian.little);
    ByteData.sublistView(bytes).setUint16(local + 6, 0, Endian.little);
    final zip = File('${temp.path}/book.zip')..writeAsBytesSync(bytes);
    expect(bridge.listFile(zip.path).map((e) => e.index), [0, 1]);
    expect(bridge.extractEntryToMemory(zip.path, 1), 'two'.codeUnits);
  });

  test('中央目录与本地头顺序不同时，原始索引仍沿用 libarchive 的物理顺序', () async {
    final temp = await _temporaryDirectory();
    final bytes = fixture('multi.zip').readAsBytesSync();
    final first = _zipHeader(bytes, 0).offsetInBytes;
    final second = _zipHeader(bytes, 1).offsetInBytes;
    final reversed = Uint8List.fromList([
      ...bytes.sublist(0, first),
      ...bytes.sublist(second, bytes.length - 22),
      ...bytes.sublist(first, second),
      ...bytes.sublist(bytes.length - 22),
    ]);
    final zip = File('${temp.path}/book.zip')..writeAsBytesSync(reversed);
    expect(bridge.listFile(zip.path).map((e) => e.name), ['01.png', '02.jpg']);
    expect(bridge.extractEntryToMemory(zip.path, 1), fixture('page.jpg').readAsBytesSync());
  });
}

// 先确认 worker 已运行，再从主 isolate 写取消标志，避免只测到排队前的短路。
Future<List<MangaNativeStatus>> _tryCancelled(MangaNativeWorker worker, SendPort ready, String out) => worker.run((native) {
  final png = fixture('page.png').readAsBytesSync();
  final path = fixture('page.zip').path;
  ready.send(null);
  final elapsed = Stopwatch()..start();
  while (!native.isCancelled && elapsed.elapsed < const Duration(seconds: 5)) {
    sleep(const Duration(milliseconds: 1));
  }
  MangaNativeStatus status(void Function() operation) {
    try {
      operation();
      return MangaNativeStatus.ok;
    } on MangaNativeException catch (e) {
      return e.status;
    }
  }

  return [
    status(() => native.listFile(path)),
    status(() => native.extractEntryToMemory(path, 0)),
    status(() => native.extractEntryToFile(path, 0, out)),
    status(() => native.probeMemory(png)),
    status(() => native.probeFile(fixture('page.png').path)),
    status(() => native.decodeTileMemory(png, const MangaTileRequest(x: 0, y: 0, width: 1, height: 1))),
  ];
});

void imageTests() {
  const scan = MangaNativeDecodeMode.scanline;
  const full = MangaNativeDecodeMode.boundedFull;
  const region = MangaNativeDecodeMode.region;
  const samples = {
    'page.jpg': (MangaNativeFormat.jpeg, scan, false),
    'progressive.jpg': (MangaNativeFormat.jpeg, full, false),
    'page.png': (MangaNativeFormat.png, scan, true),
    'animated.png': (MangaNativeFormat.png, scan, true),
    'interlaced.png': (MangaNativeFormat.png, full, true),
    'page.webp': (MangaNativeFormat.webp, region, true),
    'animated.webp': (MangaNativeFormat.webp, region, true),
    'page.jp2': (MangaNativeFormat.jp2, region, true),
    'page.j2k': (MangaNativeFormat.jp2, region, false),
    'gray16.jp2': (MangaNativeFormat.jp2, region, false),
    'page.avif': (MangaNativeFormat.avif, full, true),
    'animated.avif': (MangaNativeFormat.avif, full, true),
    'page.jxl': (MangaNativeFormat.jxl, full, true),
    'animated.jxl': (MangaNativeFormat.jxl, full, false),
  };
  for (final entry in samples.entries) {
    final name = entry.key;
    final (format, mode, alpha) = entry.value;
    test('$name 以魔数探测，按原图坐标裁剪首帧，支持采样与预乘', () {
      final file = fixture(name);
      final bytes = file.readAsBytesSync();
      final animated = name.startsWith('animated.');
      for (final info in [bridge.probeMemory(bytes), bridge.probeFile(file.path)]) {
        expect((info.format, info.mode, info.width, info.height), (format, mode, 32, 24));
        expect((info.isAnimated, info.frameCount, info.hasAlpha), (animated, animated ? 2 : 1, alpha));
        expect(info.exifOrientation, name == 'page.jpg' ? 6 : 1);
      }

      // 四个色块交界处的奇数起点能发现 WebP 偶数对齐、JPEG MCU 对齐导致的裁剪偏移。
      const area = MangaTileRequest(x: 15, y: 11, width: 2, height: 2, maxOutputBytes: 16);
      final tile = bridge.decodeTileFile(file.path, area);
      expect((tile.format, tile.width, tile.height, tile.stride), (format, 2, 2, 8));
      expect(tile.pixels, hasLength(16));
      expect(tile.pixels, bridge.decodeTileMemory(bytes, area).pixels);
      final expected = name == 'gray16.jp2'
          ? [128, 128, 128, 255, 0, 0, 0, 255, 255, 255, 255, 255, 64, 64, 64, 255]
          : [200, 100, 50, alpha ? 128 : 255, 10, 200, 80, 255, 80, 40, 220, alpha ? 64 : 255, 210, 180, 90, 255];
      for (var i = 0; i < expected.length; i++) {
        final tolerance = format == MangaNativeFormat.jpeg || format == MangaNativeFormat.avif ? 2 : 0;
        expect(tile.pixels[i], closeTo(expected[i], tolerance), reason: 'RGBA[$i]');
      }
      // 覆盖逐行、区域、有界整帧三条解码路径。参考色直接来自同一压缩图，逐字节比对。
      const layout = MangaNativeDescrambleSpec(mode: MangaNativeLayout.grid, rows: 2, cols: 2, order: [3, 0, 1, 2]);
      const fullPage = MangaTileRequest(x: 0, y: 0, width: 32, height: 24);
      final reference = bridge.decodeTileMemory(bytes, fullPage).pixels;
      final reordered = bridge.decodeTileMemory(bytes, area, descramble: layout);
      expect(reordered.pixels, [
        for (final offset in [23 * 32 + 31, 11 * 32, 31, 12 * 32])
          ...reference.sublist(offset * 4, offset * 4 + 4),
      ]);
      if (alpha) {
        const request = MangaTileRequest(x: 2, y: 2, width: 8, height: 8, premultiplyAlpha: true);
        final pixels = bridge.decodeTileMemory(bytes, request).pixels;
        expect(pixels.take(4), [closeTo(100, 1), closeTo(50, 1), closeTo(25, 1), 128]);
      }
      for (final size in [2, 4, 8]) {
        final request = MangaTileRequest(x: 8, y: 8, width: 16, height: 8, sampleSize: size);
        final scaled = bridge.decodeTileMemory(bytes, request);
        expect((scaled.width, scaled.height, scaled.stride), (16 ~/ size, 8 ~/ size, 64 ~/ size));
        expect(scaled.pixels, hasLength(scaled.height * scaled.stride));
      }
      const tooSmall = MangaTileRequest(x: 0, y: 0, width: 2, height: 2, maxOutputBytes: 15);
      expect(() => bridge.decodeTileMemory(bytes, tooSmall), failure(MangaNativeStatus.limitExceeded));
      if (mode == full) {
        const lowMemory = MangaTileRequest(x: 0, y: 0, width: 1, height: 1, maxWorkingBytes: 32 * 24 * 4 - 1);
        expect(() => bridge.decodeTileFile(file.path, lowMemory), failure(MangaNativeStatus.limitExceeded));
      }
    });
  }

  test('JPEG 只读到 SOS 头即可探测 EXIF 方向，非法值回退到 1', () {
    final jpeg = fixture('page.jpg').readAsBytesSync();
    // 夹具的首个 APP1 为大端 TIFF，Orientation 是内联 SHORT。
    expect(jpeg.sublist(40, 44), [1, 0x12, 0, 3]);
    var sos = 2;
    int nextMarker() => sos + 2 + (jpeg[sos + 2] << 8) + jpeg[sos + 3];
    while (jpeg[sos + 1] != 0xda) {
      sos = nextMarker();
    }
    final header = jpeg.sublist(0, nextMarker());
    for (var code = 1; code <= 9; code++) {
      header[49] = code;
      expect(bridge.probeMemory(header).exifOrientation, code <= 8 ? code : 1);
    }
  });

  test('逐行 PNG 用小于整图的工作区解码末尾，奇数尺寸采样向上取整', () {
    const request = MangaTileRequest(x: 1, y: 4087, width: 17, height: 9, sampleSize: 4, maxWorkingBytes: 16 << 10);
    final tile = bridge.decodeTileFile(fixture('long.png').path, request);
    expect((tile.width, tile.height, tile.stride), (5, 3, 20));
    expect(tile.pixels, [
      for (var i = 0; i < 15; i++) ...[200, 100, 50, 128],
    ]);
  });

  test('4096×16 黑白单像素竖纹错开一列后，2、4、8 倍缩小都保留网点亮度', () {
    for (final phase in [0, 1]) {
      final png = mangaTestPng(4096, 16, (sink) {
        final row = Uint8List(1 + 4096 * 4);
        for (var x = 0; x < 4096; x++) {
          final offset = 1 + x * 4;
          if ((x + phase).isOdd) row.fillRange(offset, offset + 3, 255);
          row[offset + 3] = 255;
        }
        for (var y = 0; y < 16; y++) {
          sink.add(row);
        }
      });
      for (final sample in [2, 4, 8]) {
        final request = MangaTileRequest(
          x: 0, y: 0, width: 4096, height: 16, sampleSize: sample, premultiplyAlpha: true,
        );
        final tile = bridge.decodeTileMemory(png, request);
        final pixels = tile.pixels;
        var sum = 0;
        for (var i = 0; i < pixels.length; i += 4) {
          if (pixels[i] != pixels[i + 1] || pixels[i] != pixels[i + 2] || pixels[i + 3] != 255) {
            fail('网点偏色或透明 phase=$phase sample=$sample offset=$i');
          }
          sum += pixels[i];
        }
        expect(sum / (tile.width * tile.height), closeTo(127.5, 0.5), reason: 'phase=$phase sample=$sample');
      }
    }
  });

  test('逐行与交错 PNG 跨四色块先预乘再平均，边缘只计实际像素，累加行纳入工作区', () {
    const center = MangaTileRequest(x: 15, y: 11, width: 2, height: 2, sampleSize: 2, premultiplyAlpha: true);
    for (final name in ['page.png', 'interlaced.png']) {
      expect(bridge.decodeTileFile(fixture(name).path, center).pixels, [85, 110, 63, 176], reason: name);
    }
    final png = mangaStrip(3, 3);
    MangaTileRequest corner(int budget) =>
        MangaTileRequest(x: 0, y: 0, width: 3, height: 3, sampleSize: 2, maxWorkingBytes: budget);
    const work = 3 * 4 + 2 * 4 * 4; // 一行原图 RGBA8 加一行输出 RGBA32 累加值。
    expect(() => bridge.decodeTileMemory(png, corner(work - 1)), failure(MangaNativeStatus.limitExceeded));
    expect(bridge.decodeTileMemory(png, corner(work)).pixels, [
      200, 1, 1, 128, 200, 1, 4, 128,
      200, 4, 1, 128, 200, 4, 4, 128,
    ]);
  });

  test('忽略伪装后缀，拒绝截断头、非法采样和越界坐标，FFI 前阻止整数截断', () async {
    final temp = await Directory.systemTemp.createTemp('manga-image-');
    addTearDown(() => temp.delete(recursive: true));
    final wrongName = await fixture('page.png').copy('${temp.path}/page.jpg');
    expect(bridge.probeFile(wrongName.path).format, MangaNativeFormat.png);
    expect(() => bridge.probeFile(fixture('page.zip').path), failure(MangaNativeStatus.unsupported));
    final png = fixture('page.png').readAsBytesSync();
    expect(() => bridge.probeMemory(png.sublist(0, 16)), failure(MangaNativeStatus.corrupt));
    for (final bad in [
      const MangaTileRequest(x: 0, y: 0, width: 8, height: 8, sampleSize: 3),
      const MangaTileRequest(x: 31, y: 0, width: 2, height: 1),
      const MangaTileRequest(x: 0, y: 23, width: 1, height: 2),
      const MangaTileRequest(x: 0xffffffff, y: 0, width: 2, height: 1),
    ]) {
      expect(() => bridge.decodeTileMemory(png, bad), failure(MangaNativeStatus.invalidArgument));
    }
    for (final x in [-1, 0x100000000]) {
      expect(() => bridge.decodeTileMemory(png, MangaTileRequest(x: x, y: 0, width: 1, height: 1)), throwsRangeError);
    }
  });
}

// 用源到目标的正向变换生成合成输入，横纵坐标、alpha 各有变化。余边沿用原图坐标。
image.Image _scrambledGrid(int side, int width, int height, List<int> dest) {
  final png = image.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var dx = x, dy = y;
      if (x < 3 * side && y < 2 * side) {
        final d = dest[y ~/ side * 3 + x ~/ side];
        final u = x % side, v = y % side, last = side - 1;
        final (a, b) = switch (d) {
          1 => (last - u, v),
          2 => (u, last - v),
          3 => (last - v, u),
          4 => (last - u, last - v),
          5 => (v, last - u),
          _ => (u, v),
        };
        dx = d % 3 * side + a;
        dy = d ~/ 3 * side + b;
      }
      png.setPixelRgba(x, y, dx, dy, dx + dy, dx.isEven ? 255 : 128);
    }
  }
  return png;
}

void descrambleTests() {
  const dest = [3, 5, 0, 2, 1, 4];
  const grid = MangaNativeDescrambleSpec(
    mode: MangaNativeLayout.grid,
    rows: 2,
    cols: 3,
    order: dest,
    mapping: MangaNativeMapping.srcToDest,
    transforms: MangaNativeTransform.values,
  );
  const fixed = MangaNativeDescrambleSpec(
    mode: MangaNativeLayout.fixedTile,
    tileWidth: 7,
    tileHeight: 7,
    order: [2, 4, 3, 0, 5, 1],
    transforms: MangaNativeTransform.values,
  );

  test('网格与固定块双向置换、六种逐块变换及右下余边逐字节还原，奇数坐标跨块采样预乘', () async {
    final bytes = image.encodePng(_scrambledGrid(7, 23, 15, dest));
    final temp = await _temporaryDirectory();
    final file = await File('${temp.path}/grid.png').writeAsBytes(bytes);
    for (final request in const [
      MangaTileRequest(x: 0, y: 0, width: 23, height: 15),
      MangaTileRequest(x: 5, y: 3, width: 17, height: 11, sampleSize: 2, premultiplyAlpha: true),
      MangaTileRequest(x: 6, y: 6, width: 17, height: 9, sampleSize: 4),
      MangaTileRequest(x: 21, y: 14, width: 2, height: 1, sampleSize: 8),
    ]) {
      final expected = <int>[];
      for (var y = request.y; y < request.y + request.height; y += request.sampleSize) {
        for (var x = request.x; x < request.x + request.width; x += request.sampleSize) {
          final alpha = x.isEven ? 255 : 128;
          int color(int value) => request.premultiplyAlpha ? (value * alpha + 127) ~/ 255 : value;
          expected.addAll([color(x), color(y), color(x + y), alpha]);
        }
      }
      for (final spec in [grid, fixed]) {
        final memory = bridge.decodeTileMemory(bytes, request, descramble: spec);
        final disk = bridge.decodeTileFile(file.path, request, descramble: spec);
        expect(memory.pixels, expected);
        expect(disk.pixels, expected);
      }
    }
  });

  test('现场编码 JPEG，跨 MCU、旋转块和翻转块的奇数起点采样与源像素一一对应', () {
    final bytes = image.encodeJpg(_scrambledGrid(11, 35, 23, dest), chroma: image.JpegChroma.yuv420);
    const area = MangaTileRequest(x: 0, y: 0, width: 35, height: 23);
    final source = bridge.decodeTileMemory(bytes, area);
    final decoded = bridge.decodeTileMemory(bytes, area, descramble: grid);
    // JPEG 有损，以同一 JPEG 的已解码像素为准，避免量化误差影响旋转和采样断言。
    for (var y = 0; y < 11; y++) {
      for (var x = 0; x < 11; x++) {
        final index = (y * 35 + x) * 4;
        final offset = ((11 + x) * 35 + 10 - y) * 4;
        expect(decoded.pixels.sublist(offset, offset + 4), source.pixels.sublist(index, index + 4));
      }
    }
    const crop = MangaTileRequest(x: 7, y: 5, width: 27, height: 17, sampleSize: 2);
    final tile = bridge.decodeTileMemory(bytes, crop, descramble: grid);
    expect((tile.width, tile.height), (14, 9));
    expect(tile.pixels, [
      for (var y = 5; y < 22; y += 2)
        for (var x = 7; x < 34; x += 2)
          for (var c = 0; c < 4; c++) decoded.pixels[(y * 35 + x) * 4 + c],
    ]);
  });

  test('横竖条带末条包含余量，移到首段后各源段连续排列，支持整组翻转', () {
    for (final horizontal in [true, false]) {
      final page = image.Image(width: 17, height: 17, numChannels: 4);
      // 目标分段长度 4/4/4/5，来源顺序 D A C B，各段反向。
      const coord = [16, 15, 14, 13, 12, 3, 2, 1, 0, 11, 10, 9, 8, 7, 6, 5, 4];
      for (var y = 0; y < 17; y++) {
        for (var x = 0; x < 17; x++) {
          page.setPixelRgba(x, y, horizontal ? x : coord[x], horizontal ? coord[y] : y, 8, 255);
        }
      }
      final spec = MangaNativeDescrambleSpec(
        mode: horizontal ? MangaNativeLayout.stripHorizontal : MangaNativeLayout.stripVertical,
        slices: 4,
        remainder: MangaNativeRemainder.includeInLast,
        order: const [1, 3, 2, 0],
        transforms: [horizontal ? MangaNativeTransform.flipV : MangaNativeTransform.flipH],
      );
      const area = MangaTileRequest(x: 0, y: 0, width: 17, height: 17);
      final tile = bridge.decodeTileMemory(image.encodePng(page), area, descramble: spec);
      expect(tile.pixels, [
        for (var y = 0; y < 17; y++)
          for (var x = 0; x < 17; x++) ...[x, y, 8, 255],
      ]);
    }
  });

  test('四种种子固定向量与显式置换等价，字符串转整数后离线重开结果不变', () async {
    final temp = await _temporaryDirectory();
    final file = await File('${temp.path}/strips.png').writeAsBytes(mangaStrip(5, 35));
    const area = MangaTileRequest(x: 1, y: 1, width: 3, height: 33, sampleSize: 2);
    for (final (algorithm, seed, expected) in const <(String, Object, List<int>)>[
      ('lcg32', 0x12345678, [2, 3, 6, 5, 4, 0, 1]),
      ('xorshift32', 0x12345678, [3, 2, 1, 0, 4, 6, 5]),
      ('mulberry32', 0x12345678, [2, 1, 4, 6, 0, 3, 5]),
      ('md5Strip', '分条A', [2, 4, 0, 1, 6, 3, 5]),
    ]) {
      final spec = MangaImageDescrambleSpec.fromJson({
        'mode': 'stripHorizontal',
        'seedShuffle': {'algorithm': algorithm, 'seed': seed, 'sliceCount': 7},
      });
      final explicit = MangaNativeDescrambleSpec(mode: MangaNativeLayout.stripHorizontal, slices: 7, order: expected);
      final reference = bridge.decodeTileFile(file.path, area, descramble: explicit);
      for (final layout in [spec, MangaImageDescrambleSpec.fromJson(spec.toJson(forStorage: true))]) {
        final tile = await MangaNativeImageService.decodeTileFile(_request(), file.path, area, descramble: layout);
        expect(tile.pixels, reference.pixels, reason: algorithm);
      }
    }
  });

  test('256×8192 长图逐行合成，64 KiB 工作区内分瓦片拼回全部样点', () async {
    final temp = await _temporaryDirectory();
    final order = List.generate(64, (i) => (i * 13 + 1) % 64);
    final png = mangaTestPng(256, 8192, (sink) {
      final row = Uint8List(1 + 256 * 4);
      for (var x = 0; x < 256; x++) {
        row[1 + x * 4] = x;
        row[4 + x * 4] = 255;
      }
      for (var src = 0; src < 64; src++) {
        final start = order.indexOf(src) * 128;
        for (var y = start; y < start + 128; y++) {
          for (var x = 0; x < 256; x++) {
            row[2 + x * 4] = y & 255;
            row[3 + x * 4] = y >> 8;
          }
          sink.add(row);
        }
      }
    });
    final file = await File('${temp.path}/long.png').writeAsBytes(png);
    final spec = MangaNativeDescrambleSpec(mode: MangaNativeLayout.stripHorizontal, slices: 64, order: order);
    for (final sample in [1, 2]) {
      for (var y = 0; y < 8192; y += 1024) {
        final bytes = (256 * 1024 * 4) ~/ (sample * sample);
        final area = MangaTileRequest(
          x: 0, y: y, width: 256, height: 1024, sampleSize: sample,
          maxWorkingBytes: 64 << 10, maxOutputBytes: bytes,
        );
        final tile = bridge.decodeTileFile(file.path, area, descramble: spec);
        expect(tile.pixels, hasLength(bytes));
        for (var dy = 0; dy < 1024; dy += sample) {
          for (var x = 0; x < 256; x += sample) {
            final i = ((dy ~/ sample) * 256 + x) ~/ sample * 4;
            if (tile.pixels[i] != x || tile.pixels[i + 1] != ((y + dy) & 255) ||
                tile.pixels[i + 2] != (y + dy) >> 8 || tile.pixels[i + 3] != 255) {
              fail('样点不符 x=$x y=${y + dy} sample=$sample');
            }
          }
        }
      }
    }
  });

  test('原生层拒绝非双射、长度不符、超量、冲突种子及无法无损铺满的变换，预算含布局开销', () {
    final png = fixture('page.png').readAsBytesSync();
    const pixel = MangaTileRequest(x: 0, y: 0, width: 1, height: 1);
    for (final spec in [
      for (final order in [[0], [1, 1], [2, 0], [1, 0, 2], List.filled(4097, 0)])
        MangaNativeDescrambleSpec(mode: MangaNativeLayout.stripVertical, slices: 2, order: order),
      const MangaNativeDescrambleSpec(mode: MangaNativeLayout.grid, rows: 0xffffffff, cols: 2, order: [0, 1]),
      const MangaNativeDescrambleSpec(mode: MangaNativeLayout.fixedTile, tileWidth: 0, tileHeight: 2, order: [0]),
      const MangaNativeDescrambleSpec(mode: MangaNativeLayout.grid, rows: 1, cols: 1,
          order: [0], algorithm: MangaNativeShuffle.lcg32),
      const MangaNativeDescrambleSpec(mode: MangaNativeLayout.grid, rows: 1, cols: 1,
          order: [0], transforms: [MangaNativeTransform.rot90]),
      const MangaNativeDescrambleSpec(mode: MangaNativeLayout.grid, rows: 1, cols: 1,
          order: [0], transforms: [MangaNativeTransform.none, MangaNativeTransform.flipH]),
    ]) {
      expect(() => bridge.decodeTileMemory(png, pixel, descramble: spec), failure(MangaNativeStatus.invalidArgument));
    }
    const large = MangaNativeDescrambleSpec(mode: MangaNativeLayout.stripHorizontal, slices: 2, order: [0, 0x100000001]);
    expect(() => bridge.decodeTileMemory(png, pixel, descramble: large), throwsRangeError);
    for (final area in const [
      MangaTileRequest(x: 0, y: 0, width: 2, height: 2, maxOutputBytes: 15),
      MangaTileRequest(x: 0, y: 0, width: 2, height: 2, maxWorkingBytes: 32 * 4),
    ]) {
      const valid = MangaNativeDescrambleSpec(mode: MangaNativeLayout.stripVertical, slices: 2, order: [1, 0]);
      expect(() => bridge.decodeTileMemory(png, area, descramble: valid), failure(MangaNativeStatus.limitExceeded));
    }
  });

  test('4096 格上限按相交样点预留工作区，扩大到整页后拒绝超出同一预算', () {
    final bytes = mangaStrip(64, 64);
    final spec = MangaNativeDescrambleSpec(
      mode: MangaNativeLayout.grid, rows: 64, cols: 64,
      order: List.generate(4096, (i) => 4095 - i),
    );
    const point = MangaTileRequest(x: 2, y: 3, width: 1, height: 1, maxWorkingBytes: 17 << 10);
    const page = MangaTileRequest(x: 0, y: 0, width: 64, height: 64, maxWorkingBytes: 17 << 10);
    expect(bridge.decodeTileMemory(bytes, point, descramble: spec).pixels, [200, 120, 122, 128]);
    expect(() => bridge.decodeTileMemory(bytes, page, descramble: spec), failure(MangaNativeStatus.limitExceeded));
  });

  test('解码 60000 行 PNG 期间可取消，工作 isolate 退出后回收标志和文件映射', () async {
    final temp = await _temporaryDirectory();
    final file = await File('${temp.path}/cancel.png').writeAsBytes(mangaStrip(1026, 60000));
    final worker = MangaNativeWorker();
    final started = ReceivePort();
    addTearDown(started.close);
    final result = expectLater(_cancelTile(worker, started.sendPort, file.path), failure(MangaNativeStatus.cancelled));
    await started.first;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    worker.cancel();
    await result;
    if (Platform.isLinux) expect(File('/proc/self/maps').readAsStringSync(), isNot(contains(file.path)));
  });
}

Future<MangaDecodedTile> _cancelTile(MangaNativeWorker worker, SendPort started, String path) => worker.run((native) {
  const spec = MangaNativeDescrambleSpec(mode: MangaNativeLayout.stripHorizontal, slices: 2, order: [1, 0]);
  const tile = MangaTileRequest(x: 0, y: 29999, width: 1, height: 1, maxWorkingBytes: 64 << 10);
  started.send(null);
  return native.decodeTileFile(path, tile, descramble: spec);
});
