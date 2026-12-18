import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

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
    final worker = MangaNativeWorker();
    final ready = ReceivePort();
    addTearDown(ready.close);
    final result = _tryCancelled(worker, ready.sendPort);
    await ready.first;
    worker.cancel();
    expect(await result, List.filled(5, MangaNativeStatus.cancelled));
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

  imageTests();
}

// 先确认 worker 已运行，再从主 isolate 写取消标志，避免只测到排队前的短路。
Future<List<MangaNativeStatus>> _tryCancelled(MangaNativeWorker worker, SendPort ready) => worker.run((native) {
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
