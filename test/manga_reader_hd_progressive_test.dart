import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_geometry.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/local/manga_local_source.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_offline_store.dart';
import 'package:superxd/local/manga_reader_codec.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

const _width = 2674;
const _height = 3840;
const _native = MangaNativeBridge();

// 按故障页的 SOF2 与 4:4:4 采样合成一轮交织 DC、三轮独立 AC 扫描。
// 每个分量每个 8×8 块的 DC 和 AC 各占一字节，无需外部编码器或整页位图。
Uint8List _progressiveJpeg() {
  final bytes = BytesBuilder()..add([0xff, 0xd8]);
  void marker(int id, List<int> data) => bytes.add([0xff, id, 0, data.length + 2, ...data]);
  marker(0xdb, [0, 2, ...List.filled(63, 32)]);
  marker(0xc2, [8, _height >> 8, _height & 255, _width >> 8, _width & 255, 3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0]);
  marker(0xc4, [
    0, 1, ...List.filled(15, 0), 7, // DC 码 0 后跟 7 位差值。
    0x10, 1, 1, ...List.filled(14, 0), 2, 0, // AC 码 0 后跟 2 位，码 10 表示块结束。
  ]);
  marker(0xda, [3, 1, 0, 2, 0, 3, 0, 0, 0, 0]);
  const blocks = ((_width + 7) ~/ 8) * ((_height + 7) ~/ 8);
  final dc = Uint8List(blocks * 3);
  for (var i = 0; i < blocks; i++) {
    for (var c = 0; c < 3; c++) {
      final delta = 64 + (i ~/ 2 + 13 * c) % 64;
      dc[i * 3 + c] = i.isEven ? delta : 127 - delta;
    }
  }
  bytes.add(dc);
  // 011 011 10，横纵方向各保留一个非零系数，使块内错行、错列也可见。
  final ac = Uint8List(blocks)..fillRange(0, blocks, 0x6e);
  for (var component = 1; component <= 3; component++) {
    marker(0xda, [1, component, 0, 1, 63, 0]);
    bytes.add(ac);
  }
  bytes.add([0xff, 0xd9]);
  return bytes.takeBytes();
}

MangaRequest _read() => mangaLocalRequest(MangaPurpose.read);

Matcher _fails(MangaNativeStatus status) =>
    throwsA(isA<MangaNativeException>().having((e) => e.status, 'status', status));

MangaDecodedTile _direct(
  File file,
  MangaReaderTileSpec spec, {
  int budget = 128 << 20,
  MangaImageDescrambleSpec? layout,
}) => _native.decodeTileFile(
  file.path,
  MangaTileRequest(
    x: spec.source.x,
    y: spec.source.y,
    width: spec.source.width,
    height: spec.source.height,
    sampleSize: spec.sampleSize,
    premultiplyAlpha: true,
    maxOutputBytes: spec.byteLength,
    maxWorkingBytes: budget,
  ),
  descramble: layout == null ? null : mangaNativeSpec(layout),
);

void main() {
  late Directory temp;
  late Directory cache;
  late File image;
  late MangaReaderCodec codec;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('reader-hd-');
    addTearDown(() => temp.delete(recursive: true));
    cache = await Directory('${temp.path}/cache').create();
    image = await File('${temp.path}/pages/01.jpg').create(recursive: true);
    await image.writeAsBytes(_progressiveJpeg());
    codec = MangaReaderCodec(cache);
    addTearDown(codec.close);
  });

  Future<MangaReaderPageHandle> open({MangaImageDescrambleSpec? layout}) => codec.open(
    MangaLocalPage(file: image, name: '01.jpg', revision: '1', descramble: layout),
    _read(),
  );

  test('在线校验与阅读器共用高清渐进 JPEG 预算，仍拒收截断的页尾', () async {
    final store = MangaOfflineStore(temp);
    await store.initialize(keepStaging: {}, published: []);
    final jpeg = await image.readAsBytes();
    final lease = await store.acquirePage('hd', () async => jpeg, incognito: false);
    addTearDown(lease.release);
    final probe = _native.probeFile(lease.file.path);
    expect((probe.width, probe.height, probe.mode), (_width, _height, MangaNativeDecodeMode.boundedFull));
    await expectLater(
      store.acquirePage('truncated', () async => Uint8List.sublistView(jpeg, 0, jpeg.length - 2), incognito: false),
      throwsFormatException,
    );
  });

  test('高清渐进 JPEG 归档页四档全瓦片可读，整页直解，局部块共享至原尺寸', () async {
    final archive = File('${temp.path}/volume.cbz');
    _native.writeCbz(archive.path, [(name: '01.jpg', data: await image.readAsBytes())]);
    final listing = await MangaNativeArchiveAdapter(
      resolveArchive: (_, _) => archive,
      temporaryDirectory: cache,
    ).list(_read(), 'chapter');
    final page = await codec.open(
      MangaLocalPage(
        file: archive,
        name: '01.jpg',
        revision: listing.revision,
        entryId: listing.items.single.entryId,
      ),
      _read(),
    );
    final probe = page.probe;
    expect((probe.width, probe.height, probe.mode, probe.giant), (_width, _height, MangaDecodeMode.boundedFull, false));
    const pixel = MangaReaderTileSpec(source: (x: 0, y: 0, width: 1, height: 1));
    expect(() => _direct(image, pixel, budget: 32 << 20), _fails(MangaNativeStatus.limitExceeded));
    for (final sample in [8, 4, 2, 1]) {
      final tiles = planReaderTiles(width: _width, height: _height, physicalScale: 1 / sample);
      expect(tiles, hasLength(const {8: 1, 4: 4, 2: 12, 1: 48}[sample]!));
      final previous = codec.debugFrame(page);
      final first = page.decodeTile(tiles.first, _read());
      final frame = codec.debugFrame(page);
      if (tiles.length == 1) {
        expect(frame, isNull);
      } else {
        expect(frame, allOf(isNotNull, isNot(same(previous))));
      }
      for (final (i, spec) in tiles.indexed) {
        expect(spec.sampleSize, sample);
        final tile = await (i == 0 ? first : page.decodeTile(spec, _read()));
        expect(codec.debugFrame(page), same(frame));
        expect((tile.width, tile.height, tile.stride), (spec.outputWidth, spec.outputHeight, spec.outputWidth * 4));
        expect(tile.pixels, hasLength(spec.byteLength));
        if (sample > 1 || i == 0 || i == tiles.length - 1) {
          expect(listEquals(tile.pixels, _direct(image, spec).pixels), isTrue, reason: '$sample 倍第 $i 块');
        }
      }
      if (sample == 1) {
        // 原尺寸约 39 MiB，在 48 MiB 上限内。补底图时仍复用该高清帧。
        const base = MangaReaderTileSpec(source: (x: 0, y: 0, width: _width, height: _height), sampleSize: 2);
        final tile = await page.decodeTile(base, _read());
        expect((tile.width, tile.height), (1337, 1920));
        expect(listEquals(tile.pixels, _direct(image, base).pixels), isTrue);
        expect(codec.debugFrame(page), same(frame));
        await page.decodeTile(tiles.first, _read());
        expect(codec.debugFrame(page), same(frame));
      } else {
        // 8 倍只有一个整页请求，首个局部块才创建共享帧。
        var partialFrame = frame;
        for (final area in [
          (x: _width - 19, y: _height - 17, width: 19, height: 17),
          (x: _width - 1, y: _height - 1, width: 1, height: 1),
        ]) {
          final spec = MangaReaderTileSpec(source: area, sampleSize: sample);
          final tile = await page.decodeTile(spec, _read());
          expect(tile.pixels, _direct(image, spec).pixels);
          partialFrame ??= codec.debugFrame(page);
          expect(partialFrame, isNotNull);
          expect(codec.debugFrame(page), same(partialFrame));
        }
      }
    }
    await page.decodeTile(const MangaReaderTileSpec(source: (x: 0, y: 0, width: 1, height: 1), sampleSize: 2), _read());
    expect(codec.debugFrame(page), isNotNull);
    expect(cache.listSync(recursive: true).whereType<File>(), hasLength(1));
    await page.close();
    expect(codec.debugFrame(page), isNull);
    expect(cache.listSync(), isEmpty);
    await expectLater(page.decodeTile(pixel, _read()), _fails(MangaNativeStatus.cancelled));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('共享帧首块取消不影响并发块，已过期请求不能复用，关闭中断新帧', () async {
    final page = await open();
    final tiles = planReaderTiles(width: _width, height: _height, physicalScale: 0.5);
    final cancel = Completer<void>();
    final first = page.decodeTile(tiles.first, mangaLocalRequest(MangaPurpose.read, cancel: cancel.future));
    final frame = codec.debugFrame(page);
    expect(frame, isNotNull);
    final second = page.decodeTile(tiles.last, _read());
    expect(codec.debugFrame(page), same(frame));
    cancel.complete();
    await expectLater(first, _fails(MangaNativeStatus.cancelled));
    expect(listEquals((await second).pixels, _direct(image, tiles.last).pixels), isTrue);
    expect(codec.debugFrame(page), same(frame));
    final expired = mangaLocalRequest(MangaPurpose.read, timeout: Duration.zero);
    await expectLater(page.decodeTile(tiles.first, expired), throwsA(isA<TimeoutException>()));
    final pending = page.decodeTile(
      const MangaReaderTileSpec(source: (x: 0, y: 0, width: 8, height: 8), sampleSize: 4),
      _read(),
    );
    final result = expectLater(pending, _fails(MangaNativeStatus.cancelled));
    await page.close();
    await result;
    expect(codec.debugFrame(page), isNull);
  });

  test('文件暂时不可读后可重新解码，失败任务不留在页缓存', () async {
    final page = await open();
    const spec = MangaReaderTileSpec(source: (x: 4, y: 4, width: 9, height: 5), sampleSize: 4);
    final moved = await image.parent.rename('${temp.path}/unavailable');
    await expectLater(page.decodeTile(spec, _read()), throwsA(isA<FileSystemException>()));
    expect(codec.debugFrame(page), isNull);
    await moved.rename(image.parent.path);
    expect((await page.decodeTile(spec, _read())).pixels, _direct(image, spec).pixels);
    await page.close();
  });

  test('高清渐进 JPEG 重排保留原始采样相位，非对齐块与原生重排一致', () async {
    final layout = MangaImageDescrambleSpec.fromJson({
      'mode': 'stripHorizontal', 'slices': 2, 'order': [1, 0],
    });
    final page = await open(layout: layout);
    for (final offset in [0, 1]) {
      final spec = MangaReaderTileSpec(source: (x: offset, y: 1912 + offset, width: 31, height: 31), sampleSize: 4);
      final tile = await page.decodeTile(spec, _read());
      expect(tile.pixels, _direct(image, spec, layout: layout).pixels);
    }
    await page.close();
  });

  test('交错 PNG、AVIF 和 JXL 复用预乘帧，非对齐块仍从原始坐标取样', () async {
    for (final name in ['interlaced.png', 'page.avif', 'page.jxl']) {
      final file = File('test/fixtures/manga_native/$name').absolute;
      final page = await codec.open(MangaLocalPage(file: file, name: name, revision: '1'), _read());
      expect(page.probe.mode, MangaDecodeMode.boundedFull);
      Object? frame;
      // 夹具的水平色块边界在 y=12，偏移 5 后第二个采样点从 y=8 越到 y=13。
      for (final offset in [0, 8, 5]) {
        final spec = MangaReaderTileSpec(source: (x: offset, y: offset, width: 15, height: 13), sampleSize: 8);
        final tile = await page.decodeTile(spec, _read());
        expect(tile.pixels, _direct(file, spec).pixels, reason: '$name 起点 $offset');
        frame ??= codec.debugFrame(page);
        expect(frame, isNotNull);
        expect(codec.debugFrame(page), same(frame));
      }
      const pixel = MangaReaderTileSpec(source: (x: 1, y: 1, width: 1, height: 1));
      expect((await page.decodeTile(pixel, _read())).pixels, _direct(file, pixel).pixels);
      expect(codec.debugFrame(page), allOf(isNotNull, isNot(same(frame))));
      await page.close();
      expect(codec.debugFrame(page), isNull);
    }
  });
}
